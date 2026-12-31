import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import split_view as sv


class ProbeBuildTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "The standalone harness links AppKit and WebKit")
    def test_dusk_probe_assembles_the_page_and_its_colour_engine(self):
        # Check the shipped inputs from outside the repository without
        # starting a window or waiting for every page to render.
        with tempfile.TemporaryDirectory() as directory:
            binary = Path(directory) / "dusk"
            source = Path(__file__).resolve().with_name("DuskHarness.swift")
            subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-strict-concurrency=complete",
                            "-parse-as-library", str(source), "-o", str(binary)], check=True)
            result = subprocess.run([binary, "--print-script"], cwd=directory, text=True,
                                    stdout=subprocess.PIPE, timeout=10)
            self.assertEqual(result.returncode, 0, result.stdout[:200])
            self.assertEqual(result.stdout.count("window.__officeDusk ="), 1)
            self.assertEqual(result.stdout.count("/*COLOURS*/"), 0)
            self.assertEqual(result.stdout.count("/*GLASSPAGES*/false"), 1)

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
