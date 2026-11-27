#!/usr/bin/env bash
# Install an existing key using the default Windows OpenSSH authorized-key paths.
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ssh-copy-id-windows.sh --identity PUBLIC_KEY [--port PORT] user@host

Uses an existing public key and its matching private key (normally PUBLIC_KEY
without .pub; otherwise searches private keys in the same directory).
Assumes default Windows OpenSSH configuration: Administrators use
%ProgramData%\ssh\administrators_authorized_keys; other users use
%USERPROFILE%\.ssh\authorized_keys. Custom Match/AuthorizedKeysFile rules
must be checked separately. No sshd settings or client configuration are changed.

OpenSSH handles host-key checks and Windows password prompts normally.
A prompt for "passphrase for key" unlocks your LOCAL private key, not your
Windows account. Existing ssh-agent keys are supported, including in the test.
The final test ignores SSH configuration files and connection sharing so a
different configured key or an existing connection cannot produce success.
Administrator membership does not imply elevation: the remote session must
already have permission to manage the administrator key file. SSH cannot show
a UAC consent prompt. If access is denied, arrange an appropriately privileged
remote session and rerun. Alternatively, an administrator can install this key
in the shared key file from an elevated Windows session; test login directly
afterward (rerunning setup still requires the elevated remote token).
EOF
}

die() { printf 'Error: %s\n' "$*" >&2; exit 1; }
identity= port= target=
while (($#)); do
    case $1 in
        --help|-h) usage; exit 0 ;;
        --identity|--port)
            (($# >= 2)) && [[ -n $2 && $2 != --* ]] || die "$1 requires a value"
            if [[ $1 == --identity ]]; then identity=$2; else port=$2; fi
            shift 2 ;;
        -*) die "Unknown option: $1" ;;
        *) [[ -z $target ]] || die 'Expected exactly one user@host'; target=$1; shift ;;
    esac
done
[[ -n $identity && -n $target ]] || { usage >&2; exit 1; }
[[ $target =~ ^[A-Za-z0-9_.\\-]+@([A-Za-z0-9_.-]+|\[[0-9A-Fa-f:]+\])$ ]] || die 'Expected user@host (IPv6 hosts must be bracketed)'
if [[ -n $port ]]; then
    [[ $port =~ ^[0-9]{1,5}$ ]] && ((10#$port >= 1 && 10#$port <= 65535)) || die 'Port must be 1–65535'
fi
for dependency in ssh ssh-keygen python3; do
    command -v "$dependency" >/dev/null || die "Missing dependency: $dependency"
done
[[ -f $identity && -r $identity ]] || die "Cannot read public key: $identity"
# Absolute paths also prevent a filename beginning with '-' becoming an option.
identity=$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$identity")
key_base64=$(python3 - "$identity" <<'PY'
import base64, pathlib, re, sys
key = pathlib.Path(sys.argv[1]).read_text(encoding='utf-8').strip()
if (not key or any(ord(c) < 32 and c != '\t' for c in key)
        or not re.fullmatch(r'(?:ssh-|ecdsa-|sk-)[\w@.-]+[ \t]+[A-Za-z0-9+/]+={0,2}(?:[ \t]+[^\r\n]*)?', key)):
    sys.exit('Expected one OpenSSH public-key line, without control characters')
print(base64.b64encode(key.encode('utf-8')).decode('ascii'))
PY
) || die 'Invalid public key'
fingerprint=$(ssh-keygen -l -E sha256 -f "$identity") || die 'Invalid OpenSSH public key'
read -r _ fingerprint _ <<<"$fingerprint"

# ssh-keygen can fingerprint encrypted private keys without unlocking them.
# Restrict candidates to private-key files; never generate or modify a key.
private_key=
shopt -s nullglob dotglob
candidates=("${identity%.pub}" "$(dirname "$identity")"/*)
for candidate in "${candidates[@]}"; do
    [[ -f $candidate && -r $candidate && $candidate != "$identity" ]] || continue
    IFS= read -r header < "$candidate" || continue
    [[ $header == '-----BEGIN '*PRIVATE\ KEY----- ]] || continue
    candidate_print=$(ssh-keygen -l -E sha256 -f "$candidate" 2>/dev/null) || continue
    read -r _ candidate_print _ <<<"$candidate_print"
    if [[ $candidate_print == "$fingerprint" ]]; then private_key=$candidate; break; fi
done
[[ -n $private_key ]] || die "No matching readable private key found beside $identity"

# A cmd.exe-safe token carries the code; stdin carries only Base64 key data.
# No remote temp script, and even large RSA keys do not lengthen the command.
powershell=$(cat <<'POWERSHELL'
$ErrorActionPreference = 'Stop'
try {
    $key = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([Console]::In.ReadLine()))
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $adminSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $systemSid = [Security.Principal.SecurityIdentifier]::new('S-1-5-18')
    # Groups includes deny-only SIDs in a UAC-filtered token; IsInRole does not.
    $isAdmin = @($identity.Groups | Where-Object { $_.Value -eq $adminSid.Value }).Count -gt 0
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    $elevated = $principal.IsInRole($adminSid)
    Write-Host "Administrator membership: $isAdmin; elevated administrator token: $elevated"
    if ($isAdmin -and -not $elevated) {
        throw 'Administrator account has a filtered/non-elevated token. Arrange an elevated remote token and rerun. Alternatively, have an administrator install this public key in %ProgramData%\ssh\administrators_authorized_keys from an elevated Windows session, then test key login directly. SSH cannot display UAC consent or bypass elevation.'
    }
    $path = if ($isAdmin) {
        Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    } else {
        Join-Path $env:USERPROFILE '.ssh\authorized_keys'
    }
    $directory = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $directory)) {
        [IO.Directory]::CreateDirectory($directory) | Out-Null
    }
    if (Test-Path -LiteralPath $path) {
        $item = Get-Item -LiteralPath $path -Force
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing a directory or reparse point at $path"
        }
    }
    $utf8 = [Text.UTF8Encoding]::new($false, $true)
    $existing = if ([IO.File]::Exists($path)) { [IO.File]::ReadAllText($path, $utf8) } else { '' }
    $parts = $key -split '\s+', 3
    # Recognize optional authorized_keys options, including quoted spaces.
    $options = '(?:(?:[^\s"\\]+|"(?:[^"\\]|\\.)*")+[ \t]+)?'
    $pattern = '^' + $options + [regex]::Escape($parts[0]) + '[ \t]+' + [regex]::Escape($parts[1]) + '(?:[ \t]|$)'
    $found = $false
    foreach ($line in ($existing -split '\r?\n')) {
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line.TrimStart() -cmatch $pattern) { $found = $true; break }
    }
    if (-not $found) {
        if ($existing.Length -gt 0 -and -not $existing.EndsWith("`n")) { $existing += "`r`n" }
        $existing += $key + "`r`n"
    }
    # Exact protected DACL: remove stale explicit grants as well as inheritance.
    # Only this authorized_keys file is changed, not its parent or sshd_config.
    $owner = if ($isAdmin) { $adminSid } else { $identity.User }
    $acl = [Security.AccessControl.FileSecurity]::new()
    $acl.SetOwner($owner)
    $acl.SetAccessRuleProtection($true, $false)
    $allowed = if ($isAdmin) { @($adminSid, $systemSid) } else { @($identity.User, $adminSid, $systemSid) }
    foreach ($sid in $allowed) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new($sid, 'FullControl', 'Allow')
        $acl.AddAccessRule($rule)
    }
    if (-not [IO.File]::Exists($path)) {
        # Create with the final ACL, avoiding a newly created world-readable file.
        $stream = [IO.File]::Create($path, 4096, [IO.FileOptions]::None, $acl)
        $stream.Dispose()
    } else {
        Set-Acl -LiteralPath $path -AclObject $acl
    }
    # UTF-8 without BOM; also normalizes legacy BOM-encoded existing files.
    [IO.File]::WriteAllText($path, $existing, $utf8)
    Write-Host "Key file prepared: $path"
} catch {
    [Console]::Error.WriteLine(('Windows key setup failed: ' + $_.Exception.Message))
    [Console]::Error.WriteLine('For access/ownership errors, have an administrator repair this key file from an elevated Windows session, then rerun. No SSH/UAC elevation is attempted.')
    exit 1
}
exit 0
POWERSHELL
)
# Compress the readable payload to stay below cmd.exe's 8191-character limit.
# The launcher itself still uses PowerShell's required UTF-16LE encoding.
encoded=$(printf '%s' "$powershell" | python3 -c '
import base64, gzip, sys
script = "\n".join(line.strip() for line in sys.stdin if line.strip() and not line.lstrip().startswith("#"))
packed = base64.b64encode(gzip.compress(script.encode("utf-8"))).decode("ascii")
launcher = """$ErrorActionPreference="Stop";try{
$m=[IO.MemoryStream]::new([Convert]::FromBase64String("PACKED"));
$g=[IO.Compression.GZipStream]::new($m,[IO.Compression.CompressionMode]::Decompress);
$r=[IO.StreamReader]::new($g);& ([scriptblock]::Create($r.ReadToEnd()))
}catch{[Console]::Error.WriteLine($_.Exception.Message);exit 1}""".replace("PACKED", packed)
encoded = base64.b64encode(launcher.encode("utf-16le")).decode("ascii")
if len(encoded) > 7900:
    sys.exit("Encoded command exceeds the safe cmd.exe command-line length")
print(encoded)
')
ssh_options=(-o ControlMaster=no -o ControlPath=none)
[[ -z $port ]] || ssh_options+=(-p "$port")
printf '%s\n' 'Assuming default Windows OpenSSH authorized-key paths.' 'Setup may prompt for your Windows password; private-key passphrase prompts unlock a local key.'
if ! ssh "${ssh_options[@]}" "$target" "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded" <<< "$key_base64"; then
    die 'Remote setup failed; key authentication has not been verified'
fi
printf 'Testing key-only authentication with %s (ssh-agent is supported).\n' "$private_key"
# Disable multiplexing so an existing password-authenticated connection cannot
# make this test pass. Ignore configured IdentityFile entries so another key
# cannot produce a false success. Keep passphrase prompting (no BatchMode).
if ! ssh -F /dev/null "${ssh_options[@]}" -i "$private_key" \
    -o IdentitiesOnly=yes -o PubkeyAuthentication=yes \
    -o PreferredAuthentications=publickey -o PasswordAuthentication=no \
    -o KbdInteractiveAuthentication=no "$target" 'cmd.exe /c exit 0'; then
    die 'Key-only login failed. Check the selected private key, sshd logs, and custom AuthorizedKeysFile/Match rules. A post-quantum KEX warning is separate from authentication.'
fi
printf 'Success: key-only SSH authentication verified for %s.\n' "$target"
