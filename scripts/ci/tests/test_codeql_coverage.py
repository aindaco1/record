"""Check CodeQL coverage by exact path, independently of the hosted scanner."""
import csv
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CHECK = Path(__file__).resolve().parents[1] / "check-codeql-coverage.py"


class CodeQLCoverageTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.core = "Sources/RecordCore/Nested/A, B.swift"
        self.app = "Sources/Record/App.swift"
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        for name in (self.app, self.core, "Tests/Example.swift"):
            file = self.root / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.touch()
        subprocess.run(["git", "add", "."], cwd=self.root, check=True)

    def check(self, *paths, unresolved="0", errors=""):
        with (self.root / "ExtractedFiles.csv").open("w", newline="") as rows:
            csv.writer(rows).writerows((self.root / path, "File successfully extracted.") for path in paths)
        (self.root / "UnresolvedAstNodes.csv").write_text(unresolved)
        (self.root / "ExtractionErrors.csv").write_text(errors)
        return subprocess.run([sys.executable, CHECK, self.root], cwd=self.root,
                              text=True, capture_output=True)

    def test_accepts_all_tracked_sources_without_tests(self):
        result = self.check(self.core, self.app, ".build/Generated.swift")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_complete_inventory_cannot_mask_type_resolution_failures(self):
        for unresolved, errors in [("1", ""), ("", ""), ("0", 'error,"no such module"')]:
            with self.subTest(unresolved=unresolved, errors=errors):
                result = self.check(self.core, self.app, unresolved=unresolved, errors=errors)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Incomplete Swift analysis", result.stderr)

    def test_duplicates_and_other_copies_cannot_mask_a_missing_source(self):
        for paths, missing in [
            ((), self.core),
            ((self.app, self.app, ".build/" + self.core), self.core),
            ((self.core,), self.app),
        ]:
            with self.subTest(paths=paths):
                result = self.check(*paths)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(missing, result.stderr)

    def test_rejects_empty_recordcore_inventory(self):
        subprocess.run(["git", "rm", "--cached", self.core], cwd=self.root, check=True, capture_output=True)
        self.assertNotEqual(self.check(self.app).returncode, 0)
