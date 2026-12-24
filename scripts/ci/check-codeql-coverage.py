"""Compare Swift's ExtractedFiles diagnostic with the tracked production sources."""
import csv
from pathlib import Path
import subprocess
import sys


def main():
    root = Path.cwd()
    tracked = subprocess.check_output(["git", "ls-files", "-z", "--", "Sources/*.swift"])
    expected = {name for name in tracked.decode().split("\0") if name}
    core = {name for name in expected if name.startswith("Sources/RecordCore/")}
    if not core:
        sys.exit("No tracked RecordCore Swift sources found")

    # Swift File.toString() is the absolute path, including the checkout root.
    extracted = {row[0] for row in csv.reader(sys.stdin) if row}
    missing = sorted(name for name in expected if str(root / name) not in extracted)
    if missing:
        sys.exit("CodeQL did not extract:\n" + "\n".join(missing))
    print(f"CodeQL extracted all {len(expected)} production Swift files, including {len(core)} in RecordCore.")


if __name__ == "__main__":
    main()
