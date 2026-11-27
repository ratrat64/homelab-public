#!/usr/bin/env python3
"""Local-only integration checks; ssh is mocked, no Windows host is contacted."""
import base64
import gzip
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


def mock_ssh():
    args = sys.argv[1:]
    with open(os.environ['SSH_TEST_LOG'], 'a', encoding='utf-8') as log:
        log.write(json.dumps(args) + '\n')
    setup = '-EncodedCommand ' in args[-1]
    if setup:
        assert len(args[-1]) < 8191, 'cmd.exe command length exceeded'
        encoded = args[-1].split('-EncodedCommand ', 1)[1]
        launcher = base64.b64decode(encoded, validate=True).decode('utf-16le')
        packed = re.search(r'FromBase64String\("([A-Za-z0-9+/=]+)"\)', launcher)[1]
        script = gzip.decompress(base64.b64decode(packed)).decode('utf-8')
        key64 = sys.stdin.read().strip()
        assert base64.b64decode(key64).decode('utf-8') == os.environ['SSH_TEST_KEY']
        assert 'FromBase64String([Console]::In.ReadLine())' in script
        assert "'S-1-5-32-544'" in script and "'S-1-5-18'" in script
        assert '$identity.Groups' in script and '.IsInRole($adminSid)' in script
        assert 'SetAccessRuleProtection($true, $false)' in script
        assert '[Text.UTF8Encoding]::new($false, $true)' in script
    failure = os.environ.get('SSH_TEST_FAIL')
    return 23 if failure == ('setup' if setup else 'test') else 0


def main():
    script = Path(__file__).with_name('ssh-copy-id-windows.sh')
    with tempfile.TemporaryDirectory(prefix='ssh-copy-windows-test-') as temporary:
        root = Path(temporary)
        binary = root / 'bin'
        binary.mkdir()
        mock = binary / 'ssh'
        shutil.copyfile(__file__, mock)
        mock.chmod(0o755)
        # Spaces and shell metacharacters exercise local quoting. An encrypted
        # key proves discovery does not prompt or need an unlocked private key.
        private = root / 'existing key $test'
        subprocess.run(['ssh-keygen', '-q', '-t', 'rsa', '-b', '2048', '-N', 'local-passphrase',
                        '-C', 'quoted "comment" $value café', '-f', str(private)], check=True)
        public = Path(str(private) + '.pub')
        key = public.read_text(encoding='utf-8').strip()
        log = root / 'calls.jsonl'
        env = dict(os.environ, PATH=str(binary) + os.pathsep + os.environ['PATH'],
                   SSH_TEST_LOG=str(log), SSH_TEST_KEY=key)

        def run(arguments, failure='', success=False):
            log.write_text('', encoding='utf-8')
            result = subprocess.run(['bash', str(script), *arguments], env=dict(env, SSH_TEST_FAIL=failure),
                                    text=True, capture_output=True)
            assert (result.returncode == 0) == success, result.stdout + result.stderr
            calls = [json.loads(line) for line in log.read_text().splitlines()]
            assert ('Success:' in result.stdout) == (success and bool(calls))
            return calls

        args = ['--identity', str(public), '--port', '2222', 'botond@windows.invalid']
        calls = run(args, success=True)
        assert len(calls) == 2
        assert calls[0][-2] == 'botond@windows.invalid'
        assert calls[0][calls[0].index('-p') + 1] == '2222'
        test = calls[1]
        assert test[test.index('-i') + 1] == str(private)
        for option in ('IdentitiesOnly=yes', 'PasswordAuthentication=no',
                       'KbdInteractiveAuthentication=no', 'PreferredAuthentications=publickey',
                       'ControlPath=none'):
            assert option in test
        assert test[:2] == ['-F', '/dev/null']
        assert len(run(args, failure='setup')) == 1
        assert len(run(args, failure='test')) == 2
        assert not run(['--help'], success=True)
        for invalid in ([], ['--identity'], ['--unknown'],
                        ['--identity', str(public), '--port', '0', 'botond@host'],
                        ['--identity', str(public), '--port', '65536', 'botond@host'],
                        ['--identity', str(public), '-host'],
                        ['--identity', str(public), 'botond@host', 'extra']):
            assert not run(invalid)
        # Arbitrarily named public files still discover a sibling private key.
        renamed = root / 'public-key'
        public.rename(renamed)
        assert len(run(['--identity', str(renamed), 'botond@host'], success=True)) == 2
        renamed.write_text(key + '\n' + key + '\n', encoding='utf-8')
        assert not run(['--identity', str(renamed), 'botond@host'])
        renamed.write_text(key + '\n', encoding='utf-8')
        private.unlink()
        assert not run(['--identity', str(renamed), 'botond@host'])
    print('PASS: local validation, encoded payload, private-key discovery, and SSH success/failure flow')


if __name__ == '__main__':
    sys.exit(mock_ssh() if Path(sys.argv[0]).name == 'ssh' else main())
