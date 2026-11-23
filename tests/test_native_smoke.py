"""Host orchestration regressions; these do not run a device or compile an APK."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "scripts/run_native_smoke.py"
SPEC = importlib.util.spec_from_file_location("native_smoke", SCRIPT)
smoke = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(smoke)


class NativeSmokeOrchestrationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.mobile = Path(self.temporary.name) / "mobile"
        self.mobile.mkdir()
        self.apks = self.mobile / "build/native-smoke"
        self.output = self.mobile / "build/app/outputs/flutter-apk/app-debug.apk"
        self.session = "ci-native-123456-android"
        self.patches = [
            patch.object(smoke, "MOBILE", self.mobile),
            patch.object(smoke, "ANDROID_APKS", self.apks),
            patch.dict(os.environ, {"GITHUB_RUN_ID": "123456"}),
        ]
        for item in self.patches:
            item.start()
            self.addCleanup(item.stop)

    def fake_build(self, *command, **kwargs):
        self.assertEqual(command[:3], ("flutter", "build", "apk"))
        phase = next(arg.split("=", 2)[2] for arg in command
                     if arg.startswith("--dart-define=NATIVE_TEST_PHASE="))
        self.output.parent.mkdir(parents=True, exist_ok=True)
        self.output.write_bytes(f"synthetic-test-binary-{phase}".encode())
        return subprocess.CompletedProcess(command, 0)

    def prepare(self):
        with patch.object(smoke, "run", side_effect=self.fake_build) as commands:
            smoke.prepare_android_apks(self.session)
        return commands

    def test_preparation_builds_distinct_phases_with_one_compiled_session(self):
        commands = self.prepare()
        self.assertEqual(commands.call_count, 2)
        for phase, call in zip(smoke.PHASES, commands.call_args_list):
            self.assertIn("--debug", call.args)
            self.assertIn("--no-pub", call.args)
            self.assertIn("--target-platform=android-x64", call.args)
            self.assertIn("--target=integration_test/native_tracker_test.dart", call.args)
            self.assertIn(f"--dart-define=NATIVE_TEST_PHASE={phase}", call.args)
            self.assertIn(f"--dart-define=NATIVE_TEST_SESSION={self.session}", call.args)
        session, paths = smoke.prepared_android_apks()
        self.assertEqual(session, self.session)
        self.assertEqual(set(paths), {"capture", "recover"})
        self.assertNotEqual(paths["capture"].read_bytes(), paths["recover"].read_bytes())

    def test_failed_second_build_invalidates_the_previous_complete_manifest(self):
        self.prepare()
        def fail_recovery(*command, **kwargs):
            if "--dart-define=NATIVE_TEST_PHASE=recover" in command:
                raise subprocess.CalledProcessError(1, command)
            return self.fake_build(*command, **kwargs)
        with patch.object(smoke, "run", side_effect=fail_recovery):
            with self.assertRaises(subprocess.CalledProcessError):
                smoke.prepare_android_apks(self.session)
        self.assertFalse((self.apks / "manifest.json").exists())
        with self.assertRaisesRegex(SystemExit, "Prepare both Android test APKs"):
            smoke.prepared_android_apks()

    def test_prepared_binaries_from_another_workflow_run_are_refused(self):
        self.prepare()
        with patch.dict(os.environ, {"GITHUB_RUN_ID": "different-run"}):
            with self.assertRaisesRegex(SystemExit, "different workflow run"):
                smoke.prepared_android_apks()

    def test_missing_or_changed_binary_is_refused_before_device_use(self):
        self.prepare()
        recovery = self.apks / "recover.apk"
        recovery.write_bytes(b"unexpected-binary")
        with self.assertRaisesRegex(SystemExit, "Missing or changed recover"):
            smoke.prepared_android_apks()
        recovery.unlink()
        with self.assertRaisesRegex(SystemExit, "Missing or changed recover"):
            smoke.prepared_android_apks()

    def test_android_prebuilt_drives_keep_both_phases_and_force_stop_order(self):
        self.prepare()
        commands = []
        def fake_run(*command, **kwargs):
            commands.append(command)
            stdout = "List of devices attached\nemulator-5554\tdevice\n" if command == ("adb", "devices") else ""
            return subprocess.CompletedProcess(command, 0, stdout=stdout)
        with patch.object(smoke, "run", side_effect=fake_run), \
                patch.object(smoke.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "OK\r\n", "")), \
                patch.object(smoke.threading, "Thread"), \
                patch.object(sys, "argv", [str(SCRIPT), "android", "--use-prebuilt-android"]):
            # Only the synchronous console check executes in this host test.
            # Driver success is mocked here, never evidence of a real device.
            smoke.main()
        drives = [(index, command) for index, command in enumerate(commands)
                  if command[:2] == ("flutter", "drive")]
        self.assertEqual(len(drives), 2)
        for phase, (_, command) in zip(smoke.PHASES, drives):
            self.assertIn(f"--use-application-binary={self.apks / (phase + '.apk')}", command)
            self.assertIn("--no-pub", command)
            self.assertIn("--keep-app-running", command)
            self.assertFalse(any(arg.startswith("--dart-define=") for arg in command))
        stopped = commands.index(("adb", "-s", "emulator-5554", "shell", "am", "force-stop", smoke.ANDROID_PACKAGE))
        self.assertLess(drives[0][0], stopped)
        self.assertLess(stopped, drives[1][0])
        self.assertFalse(any(command[:2] == ("flutter", "build") for command in commands))
        evidence = json.loads((self.mobile / "test-output/android-native-smoke.json").read_text())
        self.assertEqual(evidence["phases_passed"], ["capture", "recover"])
        self.assertEqual(evidence["synthetic_location_commands_accepted"], 1)
        journal = json.loads((self.mobile / "test-output/android-native-injection.json").read_text())
        self.assertIsNone(journal["failure"])
        self.assertEqual(journal["attempts"], 1)
        self.assertIn("does not establish", journal["delivery_note"])

    def test_ios_restarts_the_same_simulator_and_runs_both_phases(self):
        device = "ci-iphone"
        package = "com.kcmrshll9.milesbykc"
        devices = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-2": [
            {"udid": device, "name": "iPhone", "isAvailable": True, "state": "Booted"}]}}
        commands = []
        def fake_run(*command, **kwargs):
            commands.append(command)
            return subprocess.CompletedProcess(command, 0, stdout=json.dumps(devices))

        with patch.object(smoke, "run", side_effect=fake_run), \
                patch.object(smoke.InjectionJournal, "inject", return_value=True), \
                patch.object(smoke.threading, "Thread"), \
                patch.object(sys, "argv", [str(SCRIPT), "ios"]):
            smoke.main()

        session = "ci-native-123456-ios"
        capture = commands.index(smoke.drive_command(device, "capture", session))
        recover = commands.index(smoke.drive_command(device, "recover", session))
        self.assertEqual(commands[capture + 1:recover], [
            ("xcrun", "simctl", "shutdown", device),
            ("xcrun", "simctl", "bootstatus", device, "-b"),
        ])
        self.assertEqual(commands.count(("xcrun", "simctl", "privacy", device,
                                        "grant", "location", package)), 1)
        evidence = json.loads((self.mobile / "test-output/ios-native-smoke.json").read_text())
        self.assertEqual(evidence["phases_passed"], ["capture", "recover"])

    def test_console_exit_zero_does_not_prove_command_acceptance_or_native_delivery(self):
        journal = smoke.InjectionJournal("android", "emulator-5554")
        for response, expected in (("KO: authentication required\r\n", False),
                                   ("", False), ("OK\r\nKO: invalid command\r\n", False),
                                   ("OK\r\n", True)):
            with self.subTest(response=response), patch.object(
                    smoke.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, response, "")):
                self.assertEqual(journal.inject(journal.attempts), expected)
        evidence = journal.snapshot()
        self.assertEqual(evidence["processes_returned_zero"], 4)
        self.assertEqual(evidence["commands_accepted"], 1)
        self.assertNotIn("native_fixes", evidence)
        self.assertIn("only the native phase assertions", evidence["delivery_note"])

    def test_timeout_partial_output_and_history_are_retained_with_bounds(self):
        with patch.object(smoke, "INJECTION_HISTORY_LIMIT", 2):
            journal = smoke.InjectionJournal("android", "emulator-5554")
            with patch.object(smoke.subprocess, "run", side_effect=subprocess.TimeoutExpired(
                    ["adb"], 10, output=b"partial response", stderr=b"partial error")):
                self.assertFalse(journal.inject(0))
            timed_out = journal.snapshot()["entries"][0]
            self.assertTrue(timed_out["timed_out"])
            self.assertIsNone(timed_out["returncode"])
            self.assertEqual(timed_out["stdout"], "partial response")
            self.assertEqual(timed_out["stderr"], "partial error")
            self.assertGreaterEqual(timed_out["duration_ms"], 0)
            self.assertLessEqual(timed_out["started_at_ms"], timed_out["finished_at_ms"])
            with patch.object(smoke.subprocess, "run", return_value=subprocess.CompletedProcess(
                    [], 0, "OK\n" + "x" * 4096, "")):
                journal.inject(1)
                journal.inject(2)
            evidence = journal.snapshot()
            self.assertEqual(evidence["attempts"], 3)
            self.assertEqual(evidence["timeouts"], 1)
            self.assertEqual(evidence["entries_omitted"], 1)
            self.assertEqual([entry["index"] for entry in evidence["entries"]], [1, 2])
            self.assertTrue(all(entry["stdout_truncated"] for entry in evidence["entries"]))
            self.assertTrue(all(len(entry["stdout"]) == 2048 for entry in evidence["entries"]))
            self.assertEqual(evidence["commands_accepted"], 0)

    def test_setup_failure_replaces_previous_success_before_device_discovery(self):
        evidence = self.mobile / "test-output"
        evidence.mkdir()
        previous = evidence / "android-native-smoke.json"
        previous.write_text('{"phases_passed":["capture","recover"]}')
        with patch.object(smoke, "run", return_value=subprocess.CompletedProcess([], 0, stdout="")), \
                patch.object(sys, "argv", [str(SCRIPT), "android"]):
            with self.assertRaisesRegex(SystemExit, "emulator is required"):
                smoke.main()
        self.assertFalse(previous.exists())
        result = json.loads((evidence / "android-native-injection.json").read_text())
        self.assertEqual(result["outcome"], "failed")
        self.assertEqual(result["stage"], "setup")
        self.assertEqual(result["phases_passed"], [])
        self.assertIsNone(result["device"])
        self.assertIn("emulator is required", result["failure"]["message"])

    def test_failed_driver_retains_diagnostics_and_never_writes_success(self):
        self.prepare()
        evidence = self.mobile / "test-output"
        evidence.mkdir()
        # An earlier invocation must not make a failed invocation look passed.
        (evidence / "android-native-smoke.json").write_text('{"phases_passed":["capture","recover"]}')
        driver_error = subprocess.CalledProcessError(1, ["flutter", "drive"])
        def fake_run(*command, **kwargs):
            if command[:2] == ("flutter", "drive"):
                raise driver_error
            stdout = "emulator-5554\tdevice\n" if command == ("adb", "devices") else ""
            return subprocess.CompletedProcess(command, 0, stdout=stdout)
        with patch.object(smoke, "run", side_effect=fake_run), \
                patch.object(smoke.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "OK\n", "")), \
                patch.object(smoke.threading, "Thread"), \
                patch.object(smoke, "android_failure_diagnostics", return_value={"guest_clock": "synthetic"}) as diagnostics, \
                patch.object(sys, "argv", [str(SCRIPT), "android", "--use-prebuilt-android"]):
            with self.assertRaises(subprocess.CalledProcessError) as raised:
                smoke.main()
        self.assertIs(raised.exception, driver_error)
        self.assertFalse((evidence / "android-native-smoke.json").exists())
        journal = json.loads((evidence / "android-native-injection.json").read_text())
        self.assertEqual(journal["failure"]["type"], "CalledProcessError")
        self.assertEqual(journal["commands_accepted"], 1)
        self.assertEqual(journal["phases_passed"], [])
        self.assertEqual(journal["entries"][0]["stdout"], "OK\n")
        diagnostics.assert_called_once_with("emulator-5554")
        self.assertEqual(json.loads((evidence / "android-native-failure-diagnostics.json").read_text()),
                         {"guest_clock": "synthetic"})

    def test_unverified_console_response_fails_before_driver_and_still_saves_evidence(self):
        self.prepare()
        def fake_run(*command, **kwargs):
            return subprocess.CompletedProcess(command, 0,
                stdout="emulator-5554\tdevice\n" if command == ("adb", "devices") else "")
        with patch.object(smoke, "run", side_effect=fake_run) as commands, \
                patch.object(smoke.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "KO: rejected\n", "")), \
                patch.object(smoke, "android_failure_diagnostics", return_value={}), \
                patch.object(sys, "argv", [str(SCRIPT), "android", "--use-prebuilt-android"]):
            with self.assertRaisesRegex(RuntimeError, "No verified simulator location command acceptance"):
                smoke.main()
        self.assertFalse(any(call.args[:2] == ("flutter", "drive") for call in commands.call_args_list))
        evidence = self.mobile / "test-output"
        self.assertFalse((evidence / "android-native-smoke.json").exists())
        journal = json.loads((evidence / "android-native-injection.json").read_text())
        self.assertEqual(journal["processes_returned_zero"], 1)
        self.assertEqual(journal["commands_accepted"], 0)
        self.assertEqual(journal["entries"][0]["stdout"], "KO: rejected\n")

    def test_diagnostic_error_never_masks_failed_recovery_or_claims_success(self):
        self.prepare()
        driver_error = subprocess.CalledProcessError(7, ["flutter", "drive"])
        def fake_run(*command, **kwargs):
            if f"--use-application-binary={self.apks / 'recover.apk'}" in command:
                raise driver_error
            return subprocess.CompletedProcess(command, 0,
                stdout="emulator-5554\tdevice\n" if command == ("adb", "devices") else "")
        with patch.object(smoke, "run", side_effect=fake_run), \
                patch.object(smoke.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, "OK\n", "")), \
                patch.object(smoke.threading, "Thread"), \
                patch.object(smoke, "android_failure_diagnostics", side_effect=OSError("synthetic diagnostic failure")), \
                patch.object(sys, "argv", [str(SCRIPT), "android", "--use-prebuilt-android"]):
            with self.assertRaises(subprocess.CalledProcessError) as raised:
                smoke.main()
        self.assertIs(raised.exception, driver_error)
        evidence = self.mobile / "test-output"
        self.assertFalse((evidence / "android-native-smoke.json").exists())
        journal = json.loads((evidence / "android-native-injection.json").read_text())
        self.assertEqual(journal["phases_passed"], ["capture"])
        self.assertEqual(journal["failure"]["type"], "CalledProcessError")
        self.assertEqual(journal["commands_accepted"], 1)

    def test_android_failure_diagnostics_are_bounded_and_survive_command_timeout(self):
        responses = [subprocess.TimeoutExpired(["adb"], 8, output=b"clock partial")]
        responses += [subprocess.CompletedProcess([], 0, "x" * 40000, "")] * 3
        with patch.object(smoke.subprocess, "run", side_effect=responses) as commands:
            result = smoke.android_failure_diagnostics("emulator-5554")
        self.assertTrue(result["guest_clock"]["timed_out"])
        self.assertEqual(result["guest_clock"]["stdout"], "clock partial")
        self.assertEqual(len(result["location_providers"]["stdout"]), 32768)
        self.assertTrue(result["location_providers"]["stdout_truncated"])
        self.assertIn("recording_service", result)
        self.assertIn("recent_logcat", result)
        for call in commands.call_args_list:
            self.assertEqual(call.args[0][:3], ["adb", "-s", "emulator-5554"])
            self.assertEqual(call.kwargs["timeout"], 8)

    def test_non_prebuilt_driver_retains_the_existing_phase_defines(self):
        command = smoke.drive_command("iphone-simulator", "recover", "ci-native-local-ios")
        self.assertIn("--dart-define=NATIVE_TEST_PHASE=recover", command)
        self.assertIn("--dart-define=NATIVE_TEST_SESSION=ci-native-local-ios", command)
        self.assertIn("--keep-app-running", command)
        self.assertFalse(any(arg.startswith("--use-application-binary=") for arg in command))


if __name__ == "__main__":
    unittest.main()
