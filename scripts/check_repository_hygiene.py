#!/usr/bin/env python3
"""Reject sensitive runtime/build material among files tracked in this repository.

This is a narrow packaging check, not a substitute for secret scanning or review.
"""
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
FORBIDDEN = {".jks", ".keystore", ".p12", ".p8", ".mobileprovision", ".db",
             ".sqlite", ".sqlite3", ".apk", ".aab", ".ipa"}
MARKERS = [rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----",
           rb"gh[pousr]_[A-Za-z0-9]{36,}", rb"github_pat_[A-Za-z0-9_]{50,}"]

def main():
    files = subprocess.check_output(["git", "ls-files", "-z"], cwd=ROOT).decode().split("\0")
    errors = []
    for name in filter(None, files):
        path = ROOT / name
        if path.suffix.lower() in FORBIDDEN or path.name in {"key.properties", "capability.json"}:
            errors.append(f"Sensitive file type: {name}")
        if not path.is_file() or path.is_symlink():
            continue
        data = path.read_bytes()
        if len(data) > 2_000_000 or b"\0" in data[:2048]:
            continue
        if any(re.search(pattern, data) for pattern in MARKERS):
            errors.append(f"Possible credential material: {name}")
    if errors:
        raise SystemExit("\n".join(errors))
    print("Tracked-file hygiene checks passed.")

if __name__ == "__main__":
    main()
