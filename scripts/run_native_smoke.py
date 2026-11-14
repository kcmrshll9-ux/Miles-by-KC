#!/usr/bin/env python3
"""Run real native-channel persistence tests on a disposable CI simulator.

Uses only synthetic locations. Never points at an Android physical device.
Preserves app data between two processes so recovery tests cannot pass by
starting with an empty database. The production APK/app must be built first.
"""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / "mobile"


def run(*command: str, timeout: int = 600, capture: bool = False):
    print("+ " + " ".join(command), flush=True)
    return subprocess.run(command, cwd=MOBILE, check=True, timeout=timeout,
                          text=True, capture_output=capture)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("android", "ios"))
    parser.add_argument("--device")
    args = parser.parse_args()
    if args.platform == "android":
        listing = run("adb", "devices", capture=True).stdout.splitlines()
        candidates = [line.split()[0] for line in listing
                      if line.startswith("emulator-") and line.endswith("\tdevice")]
        device = args.device or (candidates[0] if candidates else "")
        if device not in candidates:
            raise SystemExit("A running Android emulator is required; physical devices are refused.")
        package = "com.kcmrshll9.milesbykc.dev"
        run("adb", "-s", device, "install", "-r",
            str(MOBILE / "build/app/outputs/flutter-apk/app-debug.apk"))
        for permission in ("ACCESS_COARSE_LOCATION", "ACCESS_FINE_LOCATION", "POST_NOTIFICATIONS"):
            run("adb", "-s", device, "shell", "pm", "grant", package, "android.permission." + permission)
        run("adb", "-s", device, "shell", "cmd", "location", "set-location-enabled", "true")
    else:
        devices = json.loads(run("xcrun", "simctl", "list", "devices", "available", "--json", capture=True).stdout)
        candidates = [d for runtime, group in sorted(devices["devices"].items(), reverse=True)
                      if "iOS" in runtime for d in group
                      if d.get("isAvailable") and d.get("name", "").startswith("iPhone")]
        chosen = next((d for d in candidates if d["udid"] == args.device), None) if args.device else next(iter(candidates), None)
        if not chosen:
            raise SystemExit("An available iPhone simulator is required.")
        device = chosen["udid"]
        package = "com.kcmrshll9.milesbykc"
        if chosen["state"] != "Booted":
            run("xcrun", "simctl", "boot", device)
        run("xcrun", "simctl", "bootstatus", device, "-b")
        run("xcrun", "simctl", "install", device, str(MOBILE / "build/ios/iphonesimulator/Runner.app"))
        run("xcrun", "simctl", "privacy", device, "grant", "location", package)

    stop = threading.Event()
    injected = []

    def locations():
        index = 0
        while not stop.is_set():
            # Public San Francisco coordinates, synthetic movement only.
            latitude = 37.7749 + (index % 200) * 0.00001
            if args.platform == "android":
                command = ["adb", "-s", device, "emu", "geo", "fix", "-122.4194", f"{latitude:.6f}"]
            else:
                command = ["xcrun", "simctl", "location", device, "set", f"{latitude:.6f},-122.4194"]
            try:
                result = subprocess.run(command, capture_output=True, timeout=10)
                if result.returncode == 0:
                    injected.append(index)
            except subprocess.TimeoutExpired:
                pass
            index += 1
            stop.wait(2)

    worker = threading.Thread(target=locations, daemon=True)
    worker.start()
    session = "ci-native-" + os.environ.get("GITHUB_RUN_ID", str(int(time.time()))) + "-" + args.platform
    evidence = MOBILE / "test-output"
    evidence.mkdir(exist_ok=True)
    try:
        for phase in ("capture", "recover"):
            run("flutter", "drive", "-d", device,
                "--keep-app-running",
                "--driver=test_driver/integration_test.dart",
                "--target=integration_test/native_tracker_test.dart",
                f"--dart-define=NATIVE_TEST_PHASE={phase}",
                f"--dart-define=NATIVE_TEST_SESSION={session}",
                "--dart-define=MILEAGE_SUPPORT_ENABLED=false", timeout=900)
            if phase == "capture":
                # Explicit process death, with native SQLite and permissions retained.
                if args.platform == "android":
                    run("adb", "-s", device, "shell", "am", "force-stop", package)
                else:
                    # flutter drive may already have terminated the app.
                    subprocess.run(["xcrun", "simctl", "terminate", device, package],
                                   capture_output=True, timeout=30, check=False)
        if not injected:
            raise RuntimeError("No simulator locations were injected; the native test is not valid.")
        (evidence / f"{args.platform}-native-smoke.json").write_text(json.dumps({
            "platform": args.platform, "device": device, "session": session,
            "phases_passed": ["capture", "recover"], "synthetic_location_updates": len(injected),
            "physical_device": False,
        }, indent=2) + "\n")
    finally:
        stop.set()
        worker.join(timeout=12)


if __name__ == "__main__":
    main()
