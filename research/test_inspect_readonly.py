"""Offline safety checks; does not access Bluetooth hardware."""
from pathlib import Path
import subprocess
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'inspect_translator.swift'

class ReadOnlyInspectorTests(unittest.TestCase):
    def test_no_write_or_subscription_calls(self):
        source = SCRIPT.read_text()
        for forbidden in ('.writeValue(', '.setNotifyValue(', '.discoverDescriptors('):
            self.assertNotIn(forbidden, source)

    def test_target_is_pinned(self):
        source=SCRIPT.read_text()
        self.assertIn('B01A_DEVICE_UUID',source)
        self.assertIn('configuredTargetID != nil',source)
        self.assertIn('id == targetID && requiredServices.isSubset',source)

    def test_bluetooth_free_policy_self_tests(self):
        result = subprocess.run(['swift', str(SCRIPT), '--self-test'], capture_output=True, text=True, timeout=60)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('POLICY TESTS PASSED', result.stdout)
        self.assertNotIn('Bluetooth state:', result.stdout)

if __name__ == '__main__':
    unittest.main()
