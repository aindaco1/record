"""Require complete Swift source coverage and successful CodeQL type resolution."""
import csv
from pathlib import Path
import subprocess
import sys


def main():
    diagnostics = Path(sys.argv[1])
    root = Path.cwd()
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", "Sources/*.swift"])
    expected = {name for name in tracked.decode().split("\0") if name}
    core = {name for name in expected if name.startswith("Sources/RecordCore/")}
    if not core:
        sys.exit("No tracked RecordCore Swift sources found")

    # Swift File.toString() is the absolute path, including the checkout root.
    with (diagnostics / "ExtractedFiles.csv").open(newline="") as files:
        extracted = {row[0] for row in csv.reader(files) if row}
    missing = sorted(name for name in expected if str(root / name) not in extracted)
    if missing:
        sys.exit("CodeQL did not extract:\n" + "\n".join(missing))
    print(f"CodeQL extracted all {len(expected)} production Swift files, including {len(core)} in RecordCore.")

    unresolved = (diagnostics / "UnresolvedAstNodes.csv").read_text().strip()
    with (diagnostics / "ExtractionErrors.csv").open(newline="") as errors:
        compiler_errors = sum(1 for _ in csv.reader(errors))
    print(f"CodeQL reported {unresolved or 'unknown'} unresolved AST nodes and {compiler_errors} compiler errors.")
    if unresolved != "0" or compiler_errors:
        sys.exit("Incomplete Swift analysis. Check the CodeQL compiler and SDK.")


if __name__ == "__main__":
    main()
