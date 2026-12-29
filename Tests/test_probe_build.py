import re
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import split_view as sv


class ProbeBuildTests(unittest.TestCase):
    def test_a_resigned_copy_uses_the_selected_build_and_preserves_links(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            selected = base / "another build" / "Search.app"
            binary = selected / "Contents" / "MacOS" / "Search"
            binary.parent.mkdir(parents=True)
            binary.write_text("selected")
            (selected / "link").symlink_to("Contents/MacOS/Search")
            with patch.object(sv, "APP", str(selected)), patch.object(sv, "ROOT", base):
                result = sv.copy_app(base / "copy.app")
                self.assertTrue((result / "link").is_symlink())
                self.assertEqual((result / "link").read_text(), "selected")
                (result / "link").write_text("resigned")
                self.assertEqual(binary.read_text(), "selected")

    def test_probes_do_not_bypass_the_selected_app(self):
        checkout_copy = re.compile(r"""copytree\s*\(\s*(?:Path\()?sv\.ROOT[^\n]*Search\.app""")
        for file in Path(__file__).parent.glob("*.py"):
            with self.subTest(file=file.name):
                self.assertNotRegex(file.read_text(), checkout_copy)


if __name__ == "__main__":
    unittest.main()
