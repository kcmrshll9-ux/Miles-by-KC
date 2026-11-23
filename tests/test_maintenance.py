import hashlib
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class MaintenanceSafetyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.database = Path(self.temp.name) / 'tax records.db'
        with sqlite3.connect(self.database) as c:
            c.executescript('''
                CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT);
                INSERT INTO settings VALUES('odometer_m', '100');
                CREATE TABLE raw_points(id INTEGER PRIMARY KEY, ts REAL, lat REAL,
                                        lon REAL, acc REAL, speed REAL);
                INSERT INTO raw_points VALUES(1, 1760000000, 36.33, -119.29, 5, 10);
                INSERT INTO raw_points VALUES(2, 1760000005, 36.3305, -119.29, 5, 10);
                INSERT INTO raw_points VALUES(3, 1760000605, 36.34, -119.29, 5, 10);
                CREATE TABLE shifts(id INTEGER PRIMARY KEY, start_m REAL, end_m REAL, source TEXT);
                INSERT INTO shifts VALUES(1, 50000, 50025, 'manual');
            ''')

    def digest(self):
        return hashlib.sha256(self.database.read_bytes()).hexdigest()

    def run_tool(self, name, *args):
        return subprocess.run([sys.executable, str(ROOT / name), str(self.database), *args],
                              capture_output=True, text=True, cwd=self.temp.name, timeout=15)

    def test_diagnostics_leave_entire_database_unchanged(self):
        before = self.digest()
        for script in ('backfill.py', 'find_gaps.py'):
            with self.subTest(script=script):
                result = self.run_tool(script)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn('Read-only', result.stdout)
                self.assertEqual(before, self.digest())

    def test_legacy_apply_cannot_rewrite_manual_odometer(self):
        before = self.digest()
        result = self.run_tool('backfill.py', '--apply')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('--apply is disabled', result.stderr)
        self.assertEqual(before, self.digest())

    def test_missing_database_is_not_created(self):
        missing = Path(self.temp.name) / 'missing.db'
        result = subprocess.run([sys.executable, str(ROOT / 'find_gaps.py'), str(missing)],
                                capture_output=True, text=True, timeout=15)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(missing.exists())


if __name__ == '__main__':
    unittest.main()
