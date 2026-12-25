#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
release="$(tr -d '[:space:]' < "$repo_dir/omarcs-release")"
test_root="$(mktemp -d)"
trap 'rm -rf -- "$test_root"' EXIT

mkdir -p "$test_root/assets" "$test_root/mock-bin"

# What is tested is how the executable gets there, so any program will do.
test_binary="${OMARCS_TEST_BINARY:-$test_root/omarcs}"
if [[ ! -e "$test_binary" ]]; then
  printf '#!/usr/bin/env bash\necho "omarcs $*"\n' > "$test_binary"
  chmod 0755 "$test_binary"
fi
install -m 0755 -- "$test_binary" "$test_root/assets/omarcs"

asset="omarcs-x86_64-unknown-linux-musl.tar.gz"
tar -czf "$test_root/assets/$asset" -C "$test_root/assets" omarcs
test_asset_hash="$(sha256sum "$test_root/assets/$asset" | awk '{print $1}')"

mkdir -p "$test_root/plugin"
install -m 0755 -- "$repo_dir/omarcs-plugin" "$test_root/plugin/omarcs-plugin"
install -m 0644 -- "$repo_dir/omarcs-release" "$repo_dir/omarcs-release.commit" "$test_root/plugin/"
printf '%s  %s\n' "$test_asset_hash" "$asset" > "$test_root/plugin/omarcs-release.sha256"
launcher="$test_root/plugin/omarcs-plugin"

cat > "$test_root/mock-bin/curl" <<'MOCK_CURL'
#!/usr/bin/env bash
set -euo pipefail

output=""
url=""
while (($#)); do
  if [[ "$1" == "--output" ]]; then
    output="$2"
    shift 2
  else
    url="$1"
    shift
  fi
done

test -n "$output"
source_name="${url##*/}"
cp -- "$OMARCS_TEST_ASSET_DIR/$source_name" "$output"
printf '%s\n' "$url" >> "$OMARCS_TEST_CURL_LOG"
MOCK_CURL

cat > "$test_root/mock-bin/cargo" <<'MOCK_CARGO'
#!/usr/bin/env bash
echo "launcher unexpectedly fell back to Cargo" >&2
exit 99
MOCK_CARGO
chmod 0755 "$test_root/mock-bin/curl" "$test_root/mock-bin/cargo"

export PATH="$test_root/mock-bin:$PATH"
export XDG_DATA_HOME="$test_root/data"
export XDG_CACHE_HOME="$test_root/cache"
export OMARCS_RELEASE_BASE_URL="https://release.test.invalid"
export OMARCS_TEST_ASSET_DIR="$test_root/assets"
export OMARCS_TEST_CURL_LOG="$test_root/curl.log"

"$launcher" --help >/dev/null
test -x "$XDG_DATA_HOME/omarcs/omarcs"
test "$(tr -d '\n' < "$XDG_DATA_HOME/omarcs/omarcs.version")" = \
  "release:$release:x86_64-unknown-linux-musl:$test_asset_hash"
test "$(wc -l < "$OMARCS_TEST_CURL_LOG")" -eq 1
test -z "$(find "$XDG_CACHE_HOME/omarcs" -mindepth 1 -print -quit)"

# A second launch must use the installed version without touching the network.
"$launcher" --help >/dev/null
test "$(wc -l < "$OMARCS_TEST_CURL_LOG")" -eq 1

# The downloaded archive is trusted only when it matches the checksum committed
# in the plugin snapshot. A changed release asset must not be installed.
mkdir -p "$test_root/tampered-assets"
cp -- "$test_root/assets/$asset" "$test_root/tampered-assets/$asset"
printf 'tampered\n' >> "$test_root/tampered-assets/$asset"
export XDG_DATA_HOME="$test_root/tampered-data"
export XDG_CACHE_HOME="$test_root/tampered-cache"
export OMARCS_TEST_ASSET_DIR="$test_root/tampered-assets"
if "$launcher" --help >/dev/null 2>"$test_root/tampered.log"; then
  echo "launcher installed a release asset that did not match the committed checksum" >&2
  exit 1
fi
test ! -e "$XDG_DATA_HOME/omarcs/omarcs"

# A failed release download falls back to Cargo, records the source install,
# and removes its temporary build directory. The mocks keep this test fast and
# check that exactly the pinned commit is asked for.
cat > "$test_root/mock-bin/cargo" <<'MOCK_CARGO'
#!/usr/bin/env bash
set -euo pipefail
mkdir -p "$CARGO_TARGET_DIR/release"
cp -- "$OMARCS_TEST_BINARY" "$CARGO_TARGET_DIR/release/omarcs"
printf 'cargo-called\n' >> "$OMARCS_TEST_CARGO_LOG"
MOCK_CARGO
cat > "$test_root/mock-bin/git" <<'MOCK_GIT'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$OMARCS_TEST_GIT_LOG"
MOCK_GIT
chmod 0755 "$test_root/mock-bin/cargo" "$test_root/mock-bin/git"

export XDG_DATA_HOME="$test_root/source-data"
export XDG_CACHE_HOME="$test_root/source-cache"
export OMARCS_TEST_ASSET_DIR="$test_root/missing-assets"
export OMARCS_TEST_BINARY="$test_binary"
export OMARCS_TEST_CARGO_LOG="$test_root/cargo.log"
export OMARCS_TEST_GIT_LOG="$test_root/git.log"

if ! "$launcher" --help >/dev/null 2>"$test_root/fallback.log"; then
  cat "$test_root/fallback.log" >&2
  exit 1
fi
test -x "$XDG_DATA_HOME/omarcs/omarcs"
test "$(tr -d '\n' < "$XDG_DATA_HOME/omarcs/omarcs.version")" = \
  "source:$release:$(uname -m)"
test "$(wc -l < "$OMARCS_TEST_CARGO_LOG")" -eq 1
source_commit="$(tr -d '[:space:]' < "$repo_dir/omarcs-release.commit")"
grep -q "fetch .*$source_commit" "$OMARCS_TEST_GIT_LOG"
grep -q "checkout .*$source_commit" "$OMARCS_TEST_GIT_LOG"
test -z "$(find "$XDG_CACHE_HOME/omarcs" -mindepth 1 -print -quit)"

# Installed plugin clones may contain the old in-repository Cargo build cache.
# It is generated data and should disappear after the standalone binary exists.
installed_plugin="$test_root/config/omarchy/plugins/omarcs.stats"
mkdir -p "$installed_plugin/target"
install -m 0755 -- "$repo_dir/omarcs-plugin" "$installed_plugin/omarcs-plugin"
install -m 0644 -- "$repo_dir/omarcs-release" "$repo_dir/omarcs-release.commit" "$installed_plugin/"
install -m 0644 -- "$test_root/plugin/omarcs-release.sha256" "$installed_plugin/omarcs-release.sha256"
touch "$installed_plugin/target/legacy-build-artifact"

export XDG_CONFIG_HOME="$test_root/config"
export XDG_DATA_HOME="$test_root/plugin-data"
export XDG_CACHE_HOME="$test_root/plugin-cache"
export OMARCS_TEST_ASSET_DIR="$test_root/assets"
"$installed_plugin/omarcs-plugin" --help >/dev/null
test ! -e "$installed_plugin/target"
