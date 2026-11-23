#!/usr/bin/env python3
"""Apply the tracked native recorder overlays to the Flutter platform projects."""
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / "mobile"

def main():
    count = 0
    for platform in ("android", "ios"):
        source = MOBILE / "platform" / platform
        target = MOBILE / platform
        if not source.is_dir() or not target.is_dir():
            raise SystemExit(f"Missing checked-in {platform} platform or overlay")
        for item in sorted(source.rglob("*")):
            if item.is_symlink():
                raise SystemExit(f"Unexpected overlay symlink: {item}")
            if item.is_file():
                destination = target / item.relative_to(source)
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(item, destination)
                count += 1
    print(f"Prepared {count} native recorder files.")

if __name__ == "__main__":
    main()
