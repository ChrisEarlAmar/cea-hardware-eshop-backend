#!/usr/bin/env python3
"""Send a release to the existing EC2 host and wait for its actual result."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def aws(*arguments):
    result = subprocess.run(
        ['aws', 'ssm', *arguments, '--output', 'json'],
        check=True, capture_output=True, text=True, timeout=45,
    )
    return json.loads(result.stdout)


def release_commands(sha):
    if not re.fullmatch(r'[0-9a-f]{40}', sha):
        raise ValueError('RELEASE_SHA must be a full lowercase Git commit SHA.')
    return f"""set -eu
runuser -u ec2-user -- bash -s <<'CEA_RELEASE'
set -euo pipefail
cd /opt/cea-hardware-eshop/cea-hardware-eshop-backend
exec 9>deploy/.deploy.lock
flock -n 9 || {{ echo 'Another deployment or backup is running.' >&2; exit 1; }}
export ESHOP_LOCK_HELD=1
[ -z "$(git status --porcelain)" ] || {{ echo 'Checkout has changes; reconcile them before deploying.' >&2; exit 1; }}
git fetch --no-tags origin main
git merge-base --is-ancestor {sha} FETCH_HEAD || {{ echo 'Release is not on origin/main.' >&2; exit 1; }}
git checkout --detach {sha}
bash deploy/scripts/deploy.sh
CEA_RELEASE
"""


def wait_for_command(command_id, instance_id):
    deadline = time.monotonic() + 960
    while time.monotonic() < deadline:
        try:
            result = aws('get-command-invocation', '--command-id', command_id,
                         '--instance-id', instance_id)
        except subprocess.CalledProcessError as error:
            # A new command may not yet exist on SSM's invocation-read endpoint.
            if 'InvocationDoesNotExist' not in error.stderr:
                raise
            time.sleep(5)
            continue
        status = result['Status']
        if status in ('Pending', 'InProgress', 'Delayed', 'Cancelling'):
            time.sleep(5)
            continue
        print(result.get('StandardOutputContent', ''))
        print(result.get('StandardErrorContent', ''), file=sys.stderr)
        print(f'SSM deployment result: {status}')
        return 0 if status == 'Success' and result.get('ResponseCode') == 0 else 1
    raise TimeoutError('Deployment result timed out; check SSM before retrying. The remote command may still be running.')


def main():
    instance_id = os.environ['DEPLOY_INSTANCE_ID']
    sha = os.environ['RELEASE_SHA']
    commands = release_commands(sha)
    if not re.fullmatch(r'i-(?:[0-9a-f]{8}|[0-9a-f]{17})', instance_id):
        raise ValueError('DEPLOY_INSTANCE_ID is invalid.')
    nodes = aws('describe-instance-information', '--filters',
                f'Key=InstanceIds,Values={instance_id}')['InstanceInformationList']
    if not any(node.get('PingStatus') == 'Online' for node in nodes):
        raise RuntimeError('EC2 is not online in Systems Manager. Check its running state, SSM agent and instance role.')
    with tempfile.TemporaryDirectory() as directory:
        parameters = Path(directory) / 'parameters.json'
        parameters.write_text(json.dumps({'commands': [commands], 'executionTimeout': ['900']}), encoding='utf-8')
        result = aws('send-command', '--document-name', 'AWS-RunShellScript',
                     '--instance-ids', instance_id, '--timeout-seconds', '60',
                     '--comment', f'CEA release {sha}', '--parameters', f'file://{parameters}')
    command_id = result['Command']['CommandId']
    print(f'SSM command: {command_id}; release: {sha}; instance: {instance_id}', flush=True)
    return wait_for_command(command_id, instance_id)


if __name__ == '__main__':
    try:
        if len(sys.argv) == 3 and sys.argv[1] == '--print-commands':
            # The same guarded release can be sent over an operator's existing
            # SSH connection when this AWS account cannot support OIDC.
            print(release_commands(sys.argv[2]), end='')
        elif len(sys.argv) == 1:
            sys.exit(main())
        else:
            raise ValueError('Usage: deploy_ssm.py [--print-commands <full-commit-sha>]')
    except subprocess.CalledProcessError as error:
        print(error.stderr, file=sys.stderr)
        sys.exit(1)
    except (KeyError, ValueError, RuntimeError, TimeoutError, subprocess.TimeoutExpired) as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)
