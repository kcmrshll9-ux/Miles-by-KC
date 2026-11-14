#!/usr/bin/env python3
"""Run real native-channel persistence tests on a disposable CI simulator.

Uses only synthetic locations. Never points at an Android physical device.
Preserves app data between two processes so recovery tests cannot pass by
starting with an empty database. The production APK/app must be built first.
CI prepares both Android test APKs before starting the emulator so Gradle and
the emulator do not compete for the hosted runner's memory.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / "mobile"
PHASES = ("capture", "recover")
ANDROID_APKS = MOBILE / "build/native-smoke"
ANDROID_PACKAGE = "com.kcmrshll9.milesbykc.dev"


def run(*command: str, timeout: int = 600, capture: bool = False):
    print("+ " + " ".join(command), flush=True)
    return subprocess.run(command, cwd=MOBILE, check=True, timeout=timeout,
                          text=True, capture_output=capture)


def native_session(platform: str) -> str:
    return "ci-native-" + os.environ.get("GITHUB_RUN_ID", str(int(time.time()))) + "-" + platform


def phase_defines(phase: str, session: str) -> tuple[str, ...]:
    return (f"--dart-define=NATIVE_TEST_PHASE={phase}",
            f"--dart-define=NATIVE_TEST_SESSION={session}",
            "--dart-define=MILEAGE_SUPPORT_ENABLED=false")


def apk_digest(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def prepare_android_apks(session: str) -> None:
    """Compile both phase constants now; drive-time defines cannot change an APK."""
    ANDROID_APKS.mkdir(parents=True, exist_ok=True)
    manifest = ANDROID_APKS / "manifest.json"
    # A failed second build must not leave an old manifest that looks complete.
    manifest.unlink(missing_ok=True)
    binaries = {}
    for phase in PHASES:
        run("flutter", "build", "apk", "--debug", "--no-pub",
            "--target-platform=android-x64",
            "--target=integration_test/native_tracker_test.dart",
            *phase_defines(phase, session), timeout=900)
        source = MOBILE / "build/app/outputs/flutter-apk/app-debug.apk"
        if not source.is_file() or source.stat().st_size == 0:
            raise RuntimeError(f"The {phase} integration APK was not produced.")
        destination = ANDROID_APKS / f"{phase}.apk"
        shutil.copyfile(source, destination)
        binaries[phase] = apk_digest(destination)
    if binaries["capture"] == binaries["recover"]:
        raise RuntimeError("The two phase APKs are identical; compiled phase selection was not verified.")
    manifest.write_text(json.dumps({
        "format": "miles-by-kc-native-smoke-apks", "version": 1,
        "session": session, "package": ANDROID_PACKAGE, "sha256": binaries,
    }, indent=2) + "\n")
    print(f"Prepared both native test phases for {session}; no emulator was started.", flush=True)


def prepared_android_apks() -> tuple[str, dict[str, Path]]:
    """Fail before device access if artifacts are missing, changed or from another run."""
    try:
        manifest = json.loads((ANDROID_APKS / "manifest.json").read_text())
        if (not isinstance(manifest, dict)
                or manifest.get("format") != "miles-by-kc-native-smoke-apks"
                or manifest.get("version") != 1
                or manifest.get("package") != ANDROID_PACKAGE):
            raise ValueError("Unsupported native APK manifest.")
        session = manifest["session"]
        if not isinstance(session, str) or not session.startswith("ci-native-") or len(session) > 100:
            raise ValueError("Invalid compiled native session.")
        if os.environ.get("GITHUB_RUN_ID") and session != native_session("android"):
            raise ValueError("Prepared APKs belong to a different workflow run.")
        binaries = {phase: ANDROID_APKS / f"{phase}.apk" for phase in PHASES}
        for phase, path in binaries.items():
            if not path.is_file() or path.stat().st_size == 0 or apk_digest(path) != manifest["sha256"][phase]:
                raise ValueError(f"Missing or changed {phase} integration APK.")
        if manifest["sha256"]["capture"] == manifest["sha256"]["recover"]:
            raise ValueError("The capture and recovery APKs must be distinct.")
        return session, binaries
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise SystemExit(f"Prepare both Android test APKs before starting the emulator: {error}") from error


def drive_command(device: str, phase: str, session: str, binary: Path | None = None) -> tuple[str, ...]:
    command = ("flutter", "drive", "-d", device, "--keep-app-running",
               "--driver=test_driver/integration_test.dart",
               "--target=integration_test/native_tracker_test.dart")
    if binary is not None:
        # Pinned Flutter treats this as prebuilt: no Gradle rebuild or pub get.
        # The same debug package/signature is updated with adb install -t -r.
        return command + ("--debug", "--no-pub", f"--use-application-binary={binary}")
    return command + phase_defines(phase, session)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("android", "ios"))
    parser.add_argument("--device")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--prepare-android-apks", action="store_true",
                      help="Build both Android phases without starting or contacting a device.")
    mode.add_argument("--use-prebuilt-android", action="store_true",
                      help="Run the two checked Android binaries without rebuilding beside the emulator.")
    args = parser.parse_args()
    if (args.prepare_android_apks or args.use_prebuilt_android) and args.platform != "android":
        parser.error("Prepared APK options are Android-only.")
    session = native_session(args.platform)
    if args.prepare_android_apks:
        prepare_android_apks(session)
        return
    binaries = {}
    if args.use_prebuilt_android:
        session, binaries = prepared_android_apks()
    if args.platform == "android":
        listing = run("adb", "devices", capture=True).stdout.splitlines()
        candidates = [line.split()[0] for line in listing
                      if line.startswith("emulator-") and line.endswith("\tdevice")]
        device = args.device or (candidates[0] if candidates else "")
        if device not in candidates:
            raise SystemExit("A running Android emulator is required; physical devices are refused.")
        package = ANDROID_PACKAGE
        initial_apk = binaries.get("capture", MOBILE / "build/app/outputs/flutter-apk/app-debug.apk")
        run("adb", "-s", device, "install", "-t", "-r", str(initial_apk))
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
    evidence = MOBILE / "test-output"
    evidence.mkdir(exist_ok=True)
    try:
        for phase in PHASES:
            run(*drive_command(device, phase, session, binaries.get(phase)), timeout=900)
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
