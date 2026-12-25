"""Names in Demos come from strangers, so the panel may never read them as markup."""

import unittest
from pathlib import Path

PANEL = (Path(__file__).parent.parent / "Panel.qml").read_text()


class Panel(unittest.TestCase):
    def test_every_text_is_plain(self):
        self.assertEqual(PANEL.count("Text {"), PANEL.count("textFormat: Text.PlainText"))

    def test_names_given_to_shared_modules_are_made_safe(self):
        for safe in (
            "tooltipText: root.selectedMatch ? root.safeText(root.selectedMatch.map)",
            "title: root.selectedMatch ? root.safeText(root.selectedMatch.map)",
            "root.safeText(root.selectedMatch.player.name)",
        ):
            self.assertIn(safe, PANEL)


if __name__ == "__main__":
    unittest.main()
