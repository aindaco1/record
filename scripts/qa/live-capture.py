#!/usr/bin/env python3
"""Run local-only ScreenCaptureKit checks against disposable synthetic surfaces."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "shared/dust-wave-platform/tools/macos-display"))
from support import NAME, NativeTools, serial_desktop


def build(directory):
    build = ["swift", "build", "--build-system", "swiftbuild", "-c", "release"]
    subprocess.run([*build, "--target", "RecordMedia"], check=True, cwd=ROOT)
    products = Path(subprocess.check_output(
        [*build, "--show-bin-path"], text=True, cwd=ROOT).strip())
    probe = directory / "LiveCapture"
    modules = ["RecordCore", "RecordCapture", "RecordMedia", "DustWaveUpdatePolicy",
               "DustWaveSupport", "DustWaveDiagnostics", "DustWaveSpeechCore"]
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "6", "-O", "-parse-as-library",
        "-target", "arm64-apple-macos15.0", "-I", products,
        *(products / f"{module}.o" for module in modules),
        "Sources/Record/ScreenCaptureSourcePreferences.swift",
        "Sources/Record/RegionSelectionController.swift", "Sources/Record/VideoCaptureProfile.swift",
        "scripts/qa/live-capture.swift", "-o", probe,
    ], check=True, cwd=ROOT)
    return probe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("suite", choices=["mixed", "smoke", "minute", "4k30", "4k60"])
    parser.add_argument("--controlled", action="store_true",
                        help="Pace synthetic pixel buffers directly into the writer instead of live capture")
    args = parser.parse_args()
    suite = args.suite
    if args.controlled and suite == "mixed":
        parser.error("mixed requires real display capture")
    with tempfile.TemporaryDirectory(prefix="record-capture-") as tmp:
        probe = build(Path(tmp))

        def run(*args, timeout):
            subprocess.run([probe, *map(str, args)], check=True, timeout=timeout, cwd=tmp,
                           env={**os.environ, "NSUnbufferedIO": "YES"})

        with serial_desktop():
            if suite == "mixed":
                tools = NativeTools(tmp)
                probe_screens = tools.screen_probe
                baseline = probe_screens()

                def extended_screens():
                    screens = probe_screens()
                    if len(baseline) == len(screens) == 1 and screens[0]["name"] == NAME:
                        run("extend", baseline[0]["displayID"], baseline[0]["width"], timeout=10)
                        return probe_screens()
                    return screens

                tools.screen_probe = extended_screens
                for scale in (1, 2):
                    with tools.display(1280, 720, scale) as fixture:
                        run("mixed", fixture["native"]["displayID"], scale, timeout=45)
            else:
                seconds = {"smoke": 10, "minute": 60}.get(suite, 1800)
                fps = 30 if suite == "4k30" else 60
                failed = []
                for pointer in ("visible", "highlighted"):
                    try:
                        run("controlled" if args.controlled else "live", fps, pointer, seconds,
                            timeout=seconds + 120)
                    except subprocess.CalledProcessError:
                        failed.append(pointer)
                        if seconds == 1800:
                            break
                if failed:
                    sys.exit("Capture failed for " + ", ".join(failed))


if __name__ == "__main__":
    main()
