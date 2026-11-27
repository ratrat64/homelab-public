#Requires -RunAsAdministrator

param(
    [string]$PublicKeyPath = 'C:\Users\Botond\ubuntu-key.pub'
)

$ErrorActionPreference = 'Stop'
$keyFile = "$env:ProgramData\ssh\administrators_authorized_keys"

if (-not (Test-Path -LiteralPath $PublicKeyPath -PathType Leaf)) {
    throw "Public key file not found: $PublicKeyPath"
}

$publicKey = (Get-Content -LiteralPath $PublicKeyPath -Raw).Trim()

if ($publicKey -notmatch '^ssh-rsa [A-Za-z0-9+/]+={0,2}(?:[ \t]+[^\r\n]*)?$') {
    throw "Expected a single RSA public key from id_rsa.pub."
}

New-Item -ItemType Directory -Force (Split-Path $keyFile) | Out-Null

$existingKeys = if (Test-Path -LiteralPath $keyFile) {
    @(Get-Content -LiteralPath $keyFile)
} else {
    @()
}

if ($existingKeys -contains $publicKey) {
    Write-Host 'Public key already installed.'
} else {
    # Start with a newline in case the existing file has no final newline.
    Add-Content -LiteralPath $keyFile -Encoding ascii `
        -Value ("`r`n" + $publicKey)

    Write-Host 'Public key installed.'
}

# Use SIDs so the command works with any Windows display language.
& icacls.exe $keyFile /inheritance:r
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to disable inherited permissions.'
}

& icacls.exe $keyFile /grant:r '*S-1-5-32-544:F' '*S-1-5-18:F'
if ($LASTEXITCODE -ne 0) {
    throw 'Failed to set Administrators and SYSTEM permissions.'
}

Write-Host "Key file ready: $keyFile"
