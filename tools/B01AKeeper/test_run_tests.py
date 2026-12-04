"""Offline bootstrap regression: no compiler, SwiftPM, app, or device is run."""
import contextlib
import io
from pathlib import Path
import subprocess
import unittest
from unittest.mock import Mock, call, patch

import run_tests


class RunTestsTests(unittest.TestCase):
    def setUp(self):
        self.package = Path(run_tests.__file__).resolve().parent
        self.platform = patch.object(run_tests.sys, 'platform', 'darwin')
        self.platform.start()
        self.addCleanup(self.platform.stop)
        self.runner = patch.object(run_tests.subprocess, 'run').start()
        self.addCleanup(patch.stopall)
        self.runner.return_value = subprocess.CompletedProcess([], 0, stdout='1\n')
        self.builder = patch.object(run_tests, 'build_helper').start()

    def test_builds_standard_helper_before_arm64_swift_with_passthrough(self):
        events = Mock()
        events.attach_mock(self.builder, 'build')
        events.attach_mock(self.runner, 'run')
        args = ['--enable-code-coverage', '--filter', 'SirenTimelineDecoderTests']
        self.assertEqual(run_tests.main(args), 0)
        self.assertEqual(events.mock_calls, [
            call.run(['/usr/sbin/sysctl', '-n', 'hw.optional.arm64'],
                     cwd=self.package, capture_output=True, text=True, check=True),
            call.build(self.package / '.build/native/B01ASirenDecoder'),
            call.run(['/usr/bin/arch', '-arm64', '/usr/bin/xcrun', 'swift', 'test', *args],
                     cwd=self.package, check=True),
        ])

    def test_help_has_no_build_or_subprocess_side_effects(self):
        with contextlib.redirect_stdout(io.StringIO()) as output:
            with self.assertRaises(SystemExit) as result:
                run_tests.main(['--help'])
        self.assertEqual(result.exception.code, 0)
        self.assertIn('swift test', output.getvalue())
        self.builder.assert_not_called()
        self.runner.assert_not_called()

    def test_swift_failure_keeps_exit_code(self):
        self.runner.side_effect = [subprocess.CompletedProcess([], 0, stdout='1\n'),
                                   subprocess.CalledProcessError(37, ['swift'])]
        self.assertEqual(run_tests.main([]), 37)

    def test_compiler_failure_keeps_exit_code_and_never_runs_swift(self):
        self.builder.side_effect = subprocess.CalledProcessError(42, ['clang'])
        self.assertEqual(run_tests.main([]), 42)
        self.assertEqual(self.runner.call_count, 1)

    def test_missing_libavutil_stops_without_swift(self):
        self.builder.side_effect = SystemExit('Existing public libavutil unavailable')
        with self.assertRaisesRegex(SystemExit, 'libavutil'):
            run_tests.main([])
        self.assertEqual(self.runner.call_count, 1)

    def test_sysctl_failure_keeps_exit_code_without_build(self):
        self.runner.side_effect = subprocess.CalledProcessError(11, ['sysctl'])
        self.assertEqual(run_tests.main([]), 11)
        self.builder.assert_not_called()

    def test_non_darwin_fails_without_build_or_subprocess(self):
        with patch.object(run_tests.sys, 'platform', 'linux'), contextlib.redirect_stderr(io.StringIO()):
            self.assertNotEqual(run_tests.main([]), 0)
        self.builder.assert_not_called()
        self.runner.assert_not_called()

    def test_intel_or_unknown_hardware_is_not_promised(self):
        for hardware in ['0\n', '', 'unknown']:
            self.runner.return_value.stdout = hardware
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertNotEqual(run_tests.main([]), 0)
        self.builder.assert_not_called()

    def test_optional_separator_is_not_forwarded_as_swift_argument(self):
        self.assertEqual(run_tests.main(['--', '--enable-code-coverage']), 0)
        command = self.runner.call_args.args[0]
        self.assertEqual(command[-1], '--enable-code-coverage')
        self.assertNotIn('--', command)


if __name__ == '__main__':
    unittest.main()
