"""Resource audit rejects omissions and unsafe interpolation at the CLI boundary."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / 'Scripts/check-localization.py'


class LocalizationAuditTests(unittest.TestCase):
    def test_exact_coverage_and_argument_types(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for language in ['en', 'zh-Hans', 'zh-Hant']:
                table = root / f'{language}.lproj/Fixture.strings'
                table.parent.mkdir()
                table.write_text('"one" = "%1$@ %2$ld";\n')
            def run():
                return subprocess.run([sys.executable, str(SCRIPT), '--resources', str(root)], capture_output=True, text=True)
            self.assertEqual(run().returncode, 0)
            table.write_text('"one" = "%2$ld %1$@";\n')
            self.assertEqual(run().returncode, 0, 'Positional reordering is valid')
            table.write_text('"one" = "%1$ld %2$@";\n"extra" = "x";\n')
            result = run()
            self.assertNotEqual(result.returncode, 0)
            errors = json.loads(result.stdout)['errors']
            self.assertTrue(any('keys' in error for error in errors))
            self.assertTrue(any('arguments' in error for error in errors))
