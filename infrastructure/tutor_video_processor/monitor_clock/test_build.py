import hashlib
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent


class PackageTests(unittest.TestCase):
    def build(self, destination):
        return subprocess.run([sys.executable, '-B', str(ROOT/'build.py'), str(destination)],
                              capture_output=True, text=True)

    def test_package_is_reproducible_and_contains_only_reviewed_runtime_sources(self):
        with tempfile.TemporaryDirectory(prefix='video-monitor-package-') as temporary:
            first, second = [Path(temporary)/name for name in ['first.zip', 'second.zip']]
            for destination in [first, second]:
                result = self.build(destination)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), hashlib.sha256(destination.read_bytes()).hexdigest())
            self.assertEqual(first.read_bytes(), second.read_bytes())
            with zipfile.ZipFile(first) as archive:
                self.assertEqual(set(archive.namelist()), {'index.mjs', 'clock.mjs'})
                self.assertIsNone(archive.testzip())
                for item in archive.infolist():
                    self.assertEqual(item.create_system, 3)
                    self.assertEqual(item.compress_type, zipfile.ZIP_STORED)
                for name in archive.namelist():
                    self.assertEqual(archive.read(name), (ROOT/name).read_bytes().replace(b'\r\n', b'\n'))

    def test_refuses_relative_paths_repository_outputs_and_non_zip_targets(self):
        with tempfile.TemporaryDirectory(prefix='video-monitor-invalid-package-') as temporary:
            for destination in ['relative.zip', ROOT/'never-create.zip', Path(temporary)/'state.json']:
                self.assertNotEqual(self.build(destination).returncode, 0)
                self.assertFalse(Path(destination).exists())


if __name__ == '__main__':
    unittest.main()
