"""Host orchestration regressions; these do not run a device or compile an APK."""
import importlib.util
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
                patch.object(smoke.threading, "Thread"), \
                patch.object(sys, "argv", [str(SCRIPT), "android", "--use-prebuilt-android"]):
            # No injection worker runs in this host-only test, so evidence must
            # still be refused even when mocked driver processes return zero.
            with self.assertRaisesRegex(RuntimeError, "No simulator locations"):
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
        self.assertFalse((self.mobile / "test-output/android-native-smoke.json").exists())

    def test_non_prebuilt_driver_retains_the_existing_phase_defines(self):
        command = smoke.drive_command("iphone-simulator", "recover", "ci-native-local-ios")
        self.assertIn("--dart-define=NATIVE_TEST_PHASE=recover", command)
        self.assertIn("--dart-define=NATIVE_TEST_SESSION=ci-native-local-ios", command)
        self.assertIn("--keep-app-running", command)
        self.assertFalse(any(arg.startswith("--use-application-binary=") for arg in command))


if __name__ == "__main__":
    unittest.main()
