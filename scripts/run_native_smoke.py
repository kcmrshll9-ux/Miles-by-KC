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
from collections import deque
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / "mobile"
PHASES = ("capture", "recover")
ANDROID_APKS = MOBILE / "build/native-smoke"
ANDROID_PACKAGE = "com.kcmrshll9.milesbykc.dev"
INJECTION_HISTORY_LIMIT = 256
INJECTION_OUTPUT_LIMIT = 2048


def run(*command: str, timeout: int = 600, capture: bool = False, env: dict | None = None):
    print("+ " + " ".join(command), flush=True)
    return subprocess.run(command, cwd=MOBILE, check=True, timeout=timeout,
                          text=True, capture_output=capture, env=env)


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


def run_ios_phase(device: str, package: str, phase: str, session: str,
                  container: Path, evidence: Path) -> int:
    # Each launch gets a fresh result path. A prior process cannot satisfy the
    # next phase, even when rerunning the host against the same simulator.
    with tempfile.TemporaryDirectory(dir=container / "tmp", prefix="native-smoke-") as folder:
        result = Path(folder) / "result.json"
        env = {**os.environ, "SIMCTL_CHILD_MILES_SIMULATOR_PHASE": phase,
               "SIMCTL_CHILD_MILES_SIMULATOR_RESULT": str(result)}
        launched = run("xcrun", "simctl", "launch",
                       f"--stdout={evidence / f'ios-{phase}.stdout'}",
                       f"--stderr={evidence / f'ios-{phase}.stderr'}",
                       device, package, "--enable-checked-mode", "--verify-entry-points",
                       capture=True, env=env, timeout=60)
        pid = int(launched.stdout.strip().rsplit(": ", 1)[-1])
        print(f"Launched {phase} as simulator process {pid}.", flush=True)
        deadline = time.monotonic() + 210  # The device test itself has a 3-minute timeout.
        while not result.is_file():
            if time.monotonic() >= deadline:
                # Preserve the native startup evidence even if Dart never starts.
                sample = evidence / f"ios-{phase}-sample.txt"
                recorded_command(["sample", str(pid), "1", "-file", str(sample)], timeout=8)
                if sample.is_file():
                    stack = sample.read_text(errors="replace").split("Call graph:")[-1]
                    print(stack[:7000], flush=True)
                logs = recorded_command(["xcrun", "simctl", "spawn", device, "log", "show",
                                         "--last", "4m", "--style", "compact", "--predicate",
                                         f'processIdentifier == {pid}'], timeout=20, output_limit=64000)
                (evidence / f"ios-{phase}-system.log").write_text(logs["stdout"])
                print(logs["stdout"][-7000:], flush=True)
                raise TimeoutError(f"No {phase} result from process {pid}; see simulator output.")
            time.sleep(.25)
        receipt = json.loads(result.read_text())
        (evidence / f"ios-{phase}-result.json").write_text(json.dumps(receipt, indent=2) + "\n")
        data = receipt.get("data") or {}
        if (receipt.get("passed") is not True or receipt.get("pid") != pid
                or receipt.get("phase") != phase or receipt.get("session") != session
                or data.get("platform") != "ios" or data.get("phase") != phase
                or data.get("sessionId") != session or data.get("fixCount", 0) < 1):
            raise RuntimeError(f"Invalid or failed {phase} result: {receipt}")
        return pid


def recorded_command(command: list[str], *, timeout: int = 10,
                     output_limit: int = INJECTION_OUTPUT_LIMIT) -> dict:
    """Retain bounded diagnostic output, including partial timeout responses."""
    started = time.monotonic()
    record = {"command": command, "started_at_ms": int(time.time() * 1000),
              "returncode": None, "timed_out": False}
    stdout = stderr = ""
    try:
        result = subprocess.run(command, capture_output=True, timeout=timeout, text=True)
        record["returncode"] = result.returncode
        stdout, stderr = result.stdout, result.stderr
    except subprocess.TimeoutExpired as error:
        record["timed_out"] = True
        stdout, stderr = error.stdout, error.stderr
    except OSError as error:
        record["error"] = str(error)[:output_limit]
    record["finished_at_ms"] = int(time.time() * 1000)
    record["duration_ms"] = round((time.monotonic() - started) * 1000)
    for key, value in (("stdout", stdout), ("stderr", stderr)):
        if isinstance(value, bytes):
            value = value.decode("utf-8", errors="replace")
        value = value or ""
        record[key] = value[:output_limit]
        record[key + "_truncated"] = len(value) > output_limit
    return record


class InjectionJournal:
    """Console acceptance is transport evidence, never proof of a native fix."""

    def __init__(self, platform: str, device: str):
        self.platform, self.device = platform, device
        self.entries = deque(maxlen=INJECTION_HISTORY_LIMIT)
        self.attempts = self.process_successes = self.accepted = self.timeouts = 0
        self.lock = threading.Lock()

    def inject(self, index: int) -> bool:
        # Public San Francisco coordinates, synthetic movement only.
        latitude = 37.7749 + (index % 200) * 0.00001
        command = (["adb", "-s", self.device, "emu", "geo", "fix", "-122.4194", f"{latitude:.6f}"]
                   if self.platform == "android" else
                   ["xcrun", "simctl", "location", self.device, "set", f"{latitude:.6f},-122.4194"])
        record = recorded_command(command)
        process_ok = record["returncode"] == 0 and not record["timed_out"]
        accepted = process_ok
        if self.platform == "android":
            # adb emu can return zero even when its console response is KO.
            # Require the command's OK response; an empty/unknown response is
            # not verified acceptance. This still does not prove OS delivery.
            lines = [line.strip() for line in (record["stdout"] + "\n" + record["stderr"]).splitlines()]
            accepted = process_ok and "OK" in lines and not any(line.startswith("KO") for line in lines)
            accepted = accepted and not record["stdout_truncated"] and not record["stderr_truncated"]
        record.update({"index": index, "process_returned_zero": process_ok,
                       "command_accepted": accepted})
        with self.lock:
            self.attempts += 1
            self.process_successes += int(process_ok)
            self.accepted += int(accepted)
            self.timeouts += int(record["timed_out"])
            self.entries.append(record)
        if index == 0 or not accepted:
            print("Synthetic location command: " + json.dumps(record), flush=True)
        return accepted

    def snapshot(self) -> dict:
        with self.lock:
            return {"attempts": self.attempts, "processes_returned_zero": self.process_successes,
                    "commands_accepted": self.accepted, "timeouts": self.timeouts,
                    "entry_limit": INJECTION_HISTORY_LIMIT, "output_character_limit": INJECTION_OUTPUT_LIMIT,
                    "entries_omitted": self.attempts - len(self.entries), "entries": list(self.entries),
                    "delivery_note": "Command acceptance does not establish a native location callback or durable capture; only the native phase assertions test those."}


def android_failure_diagnostics(device: str) -> dict:
    """Read-only diagnostics from the already validated disposable emulator."""
    commands = {
        "guest_clock": ["shell", "date", "-u", "+%Y-%m-%dT%H:%M:%SZ"],
        "location_providers": ["shell", "dumpsys", "location"],
        "recording_service": ["shell", "dumpsys", "activity", "services", ANDROID_PACKAGE],
        "recent_logcat": ["logcat", "-d", "-t", "200"],
    }
    return {name: recorded_command(["adb", "-s", device, *arguments], timeout=8, output_limit=32768)
            for name, arguments in commands.items()}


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
        sdk = run("xcrun", "--sdk", "iphonesimulator", "--show-sdk-version", capture=True).stdout.strip()
        sdk_runtime = "com.apple.CoreSimulator.SimRuntime.iOS-" + sdk.replace(".", "-")
        candidates = [d for runtime, group in devices["devices"].items()
                      if runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
                      and (args.device or runtime == sdk_runtime)
                      for d in group if d.get("isAvailable") and d.get("name", "").startswith("iPhone")]
        chosen = next((d for d in candidates if d["udid"] == args.device), None) if args.device else next(iter(candidates), None)
        print(f"iPhone simulator SDK {sdk}, selected device: {chosen}", flush=True)
        if not chosen:
            raise SystemExit("An available iPhone simulator is required.")
        device = chosen["udid"]
        package = "com.kcmrshll9.milesbykc"
        if chosen["state"] != "Booted":
            run("xcrun", "simctl", "boot", device)
        run("xcrun", "simctl", "bootstatus", device, "-b")
        run("flutter", "build", "ios", "--simulator", "--debug", "--no-pub",
            "--target=integration_test/native_tracker_test.dart",
            f"--dart-define=NATIVE_TEST_SESSION={session}", timeout=900)
        run("xcrun", "simctl", "install", device, str(MOBILE / "build/ios/iphonesimulator/Runner.app"))
        run("xcrun", "simctl", "privacy", device, "grant", "location", package)
        container = Path(run("xcrun", "simctl", "get_app_container", device, package,
                             "data", capture=True).stdout.strip())

    stop = threading.Event()
    journal = InjectionJournal(args.platform, device)

    def locations():
        index = 1
        while not stop.is_set():
            journal.inject(index)
            index += 1
            stop.wait(2)

    evidence = MOBILE / "test-output"
    evidence.mkdir(exist_ok=True)
    success_path = evidence / f"{args.platform}-native-smoke.json"
    success_path.unlink(missing_ok=True)
    failure_path = evidence / f"{args.platform}-native-failure-diagnostics.json"
    failure_path.unlink(missing_ok=True)
    worker = None
    phases_passed = []
    failure = None
    try:
        # One explicit readiness check, not a retry of the native assertions.
        # Requiring console acceptance avoids launching a test with a known
        # broken injector; the native 50-second fresh-fix checks remain intact.
        if not journal.inject(0):
            raise RuntimeError("No verified simulator location command acceptance. "
                               "See the native-injection diagnostic artifact; no native phase was started.")
        worker = threading.Thread(target=locations, daemon=True)
        worker.start()
        ios_pids = []
        for phase in PHASES:
            if args.platform == "ios":
                pid = run_ios_phase(device, package, phase, session, container, evidence)
                if pid in ios_pids:
                    raise RuntimeError("Recovery ran in the capture process.")
                ios_pids.append(pid)
            else:
                run(*drive_command(device, phase, session, binaries.get(phase)), timeout=900)
            phases_passed.append(phase)
            if phase == "capture":
                # Explicit process death, with native SQLite and permissions retained.
                if args.platform == "android":
                    run("adb", "-s", device, "shell", "am", "force-stop", package)
                else:
                    run("xcrun", "simctl", "terminate", device, package, timeout=30)
        success_path.write_text(json.dumps({
            "platform": args.platform, "device": device, "session": session,
            "phases_passed": phases_passed,
            "synthetic_location_commands_accepted": journal.snapshot()["commands_accepted"],
            "physical_device": False,
        }, indent=2) + "\n")
    except BaseException as error:
        failure = {"type": type(error).__name__, "message": str(error)[:4096]}
        raise
    finally:
        stop.set()
        if worker is not None:
            worker.join(timeout=12)
        # Keep command timing/output even when flutter drive fails. Diagnostic
        # collection must never replace the original failed driver exception.
        try:
            (evidence / f"{args.platform}-native-injection.json").write_text(json.dumps({
                "schema_version": 1, "platform": args.platform, "device": device,
                "session": session, "physical_device": False, "phases_passed": phases_passed,
                "failure": failure, **journal.snapshot(),
            }, indent=2) + "\n")
            if failure is not None and args.platform == "android":
                failure_path.write_text(json.dumps(android_failure_diagnostics(device), indent=2) + "\n")
        except Exception as diagnostic_error:
            if failure is None:
                raise
            print(f"Could not retain all native failure diagnostics: {diagnostic_error}", file=sys.stderr, flush=True)


if __name__ == "__main__":
    main()
