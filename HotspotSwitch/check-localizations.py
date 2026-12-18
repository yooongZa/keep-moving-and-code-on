"""Check built-in UI strings before compiling the app or running its tests."""
import json
from pathlib import Path
import re
import subprocess
import sys


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key {key!r}")
        result[key] = value
    return result


def check_keys(path, entries, expected):
    if entries.keys() != expected:
        sys.exit(f"{path}: missing {sorted(expected - entries.keys())}, "
                 f"unexpected {sorted(entries.keys() - expected)}")
    for key, value in entries.items():
        if not isinstance(value, str) or not value.strip():
            sys.exit(f"{path}: empty or invalid value for {key!r}")


root = Path(__file__).resolve().parent
permissions = {"NSLocationUsageDescription", "NSLocationWhenInUseUsageDescription",
               "NSLocalNetworkUsageDescription"}
languages = sys.argv[1:] or sorted(folder.stem for folder in root.glob("*.lproj"))
if not languages:
    sys.exit("Missing localization folders")
keys = None
for language in languages:
    folder = root / (language + ".lproj")
    path = folder / "InfoPlist.strings"
    info = subprocess.check_output(["/usr/bin/plutil", "-convert", "json", "-o", "-", str(path)])
    check_keys(path, json.loads(info), permissions)
    path = folder / "Messages.json"
    try:
        messages = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)
    except ValueError as error:
        sys.exit(f"{path}: {error}")
    if keys is None:
        keys = set(messages)
    check_keys(path, messages, keys)
    for key, value in messages.items():
        if sorted(re.findall(r"\{\d+\}", key)) != sorted(re.findall(r"\{\d+\}", value)):
            sys.exit(f"{path}: incorrect placeholders for {key!r}")

# Localization keys are literal English strings, with arguments passed separately.
call = re.compile(r'\b(?:L|language\.text)\(("(?:\\.|[^"\\])*")')
for source in sorted(root.glob("*.swift")):
    if source.name.endswith("Tests.swift"):
        continue
    for literal in call.findall(source.read_text(encoding="utf-8")):
        if json.loads(literal) not in keys:
            sys.exit(f"{source}: missing localization for {literal}")
print(f"Checked {len(keys)} messages in {len(languages)} languages")
