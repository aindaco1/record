#!/usr/bin/env python3
"""Require the five local recording actions and their packaged translations."""
import json
from pathlib import Path
import subprocess
import sys

resources = Path(sys.argv[1]) / "Contents/Resources"
metadata = json.loads((resources / "Metadata.appintents/extract.actionsdata").read_text())
expected = {"StartRecordingIntent", "StopRecordingIntent", "PauseRecordingIntent",
            "ResumeRecordingIntent", "RecordingStatusIntent"}
extra = {"MarkKeeperIntent", "CheckRecordingInputsIntent"} if sys.argv[2:] == ["--siri-preview"] else set()
for identifier in extra:
    assert metadata["actions"][identifier]["availabilityAnnotations"]["LNPlatformNameMACOS"]["introducedVersion"] == "27.3"
assert set(metadata["actions"]) == expected | extra, "Missing or unexpected recording actions"
if sorted(s["actionIdentifier"] for s in metadata["autoShortcuts"]) != sorted(expected):
    raise SystemExit("Record shortcut inventory changed")
tools = {key for key, action in metadata["actions"].items()
         if "com.apple.link.systemProtocol.ToolIntent" in action["systemProtocols"]}
if tools != (expected | extra if sys.argv[2:] == ["--siri-preview"] else set()):
    raise SystemExit("Siri tools must be present only in the opt-in preview")
for identifier in expected:
    action = metadata["actions"][identifier]
    assert action["openAppWhenRun"], "Recording actions must use the running app"
mode = next(item for item in metadata["enums"] if item["identifier"] == "RecordingIntentMode")
assert {item["identifier"] for item in mode["cases"]} == {"screen", "audio", "dictation"}
for language in ("en", "es"):
    for catalog in ("Localizable", "AppShortcuts"):
        path = resources / f"{language}.lproj/{catalog}.strings"
        result = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)])
        strings = json.loads(result)
        if catalog == "Localizable":
            if extra:
                assert strings.get("Mark a Keeper") and strings.get("Check Recording Inputs")
            for title in ("Start Recording", "Stop Recording", "Pause Recording",
                          "Resume Recording", "Recording Status", "Quick Dictation"):
                assert strings.get(title), f"Missing {language} action: {title}"
        else:
            assert len(strings) == 5 and all("${applicationName}" in value for value in strings.values())
print("App Intents metadata and English/Spanish resources verified")
