import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('deploy_ssm', Path(__file__).parents[1] / 'scripts/deploy_ssm.py')
deploy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(deploy)


class DeploymentTests(unittest.TestCase):
    def test_release_rejects_shell_injection_and_incomplete_commits(self):
        for sha in ('', '4e59d57', 'a' * 40 + ';id', '$(id)', 'A' * 40):
            with self.subTest(sha=sha), self.assertRaises(ValueError):
                deploy.release_commands(sha)

    @patch.dict(deploy.os.environ, {'RELEASE_SHA': 'a' * 40, 'DEPLOY_INSTANCE_ID': 'i-0f6ca8c3f30df43e7'})
    @patch.object(deploy, 'aws', return_value={'InstanceInformationList': []})
    def test_stopped_or_unmanaged_instance_never_receives_a_deployment(self, aws):
        with self.assertRaisesRegex(RuntimeError, 'not online'):
            deploy.main()
        aws.assert_called_once()

    @patch.dict(deploy.os.environ, {'RELEASE_SHA': 'a' * 40, 'DEPLOY_INSTANCE_ID': 'i-invalid;id'})
    @patch.object(deploy, 'aws')
    def test_invalid_instance_id_never_reaches_aws(self, aws):
        with self.assertRaises(ValueError):
            deploy.main()
        aws.assert_not_called()

    @patch.object(deploy.time, 'sleep')
    @patch.object(deploy, 'aws')
    def test_waits_through_eventual_consistency_and_running_state(self, aws, sleep):
        aws.side_effect = [
            subprocess.CalledProcessError(1, 'aws', stderr='InvocationDoesNotExist'),
            {'Status': 'InProgress'},
            {'Status': 'Success', 'ResponseCode': 0},
        ]
        self.assertEqual(deploy.wait_for_command('command', 'instance'), 0)
        self.assertEqual(sleep.call_count, 2)

    @patch.object(deploy, 'aws', return_value={'Status': 'Failed', 'ResponseCode': 1})
    def test_failed_remote_command_fails_the_workflow(self, aws):
        self.assertEqual(deploy.wait_for_command('command', 'instance'), 1)

    @patch.object(deploy, 'aws', side_effect=subprocess.CalledProcessError(1, 'aws', stderr='AccessDenied'))
    def test_access_errors_are_not_retried_as_eventual_consistency(self, aws):
        with self.assertRaises(subprocess.CalledProcessError):
            deploy.wait_for_command('command', 'instance')
        aws.assert_called_once()

    @patch.object(deploy.time, 'monotonic', side_effect=[0, 961])
    def test_wait_has_a_deadline(self, monotonic):
        with self.assertRaises(TimeoutError):
            deploy.wait_for_command('command', 'instance')

    def test_operator_can_generate_an_ssh_payload_without_aws_configuration(self):
        environment = {key: value for key, value in os.environ.items()
                       if key not in ('RELEASE_SHA', 'DEPLOY_INSTANCE_ID') and not key.startswith('AWS_')}
        result = subprocess.run(
            [sys.executable, spec.origin, '--print-commands', 'a' * 40],
            capture_output=True, text=True, env=environment, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, deploy.release_commands('a' * 40))

    def test_invalid_operator_release_produces_no_remote_shell_input(self):
        result = subprocess.run(
            [sys.executable, spec.origin, '--print-commands', 'a' * 40 + ';id'],
            capture_output=True, text=True, timeout=10,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, '')


if __name__ == '__main__':
    unittest.main()
