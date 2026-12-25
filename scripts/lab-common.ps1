<#
.SYNOPSIS
    Shared helpers for the lab scripts: generated VM passwords and SSH key login.
    Dot-source it: . "$PSScriptRoot\lab-common.ps1"
#>

# Generated passwords live here. The file is listed in .gitignore.
$LabSecretsPath = Join-Path $PSScriptRoot "lab-secrets.json"

function ConvertTo-LabBytes {
    # Converts sizes from lab-config.json, such as "8GB", to bytes.
    param ([string]$Size)
    if ($Size -notmatch '^(\d+)(MB|GB|TB)$') { throw "Invalid size '$Size' in lab-config.json. Use a value such as 8GB." }
    return [long]$Matches[1] * @{ MB = 1MB; GB = 1GB; TB = 1TB }[$Matches[2]]
}

function New-LabPassword {
    # 32 characters, so one random byte maps to a character without bias.
    # Look-alikes (l, o, 0, 1) are left out because it may be typed in the VM console.
    $Alphabet = "abcdefghijkmnpqrstuvwxyz23456789"
    $Bytes = New-Object byte[] 20
    $Rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $Rng.GetBytes($Bytes) } finally { $Rng.Dispose() }
    return -join ($Bytes | ForEach-Object { $Alphabet[$_ % 32] })
}

function Get-LabSecrets {
    # Returns the VM passwords, generating them on first use.
    if (!(Test-Path $LabSecretsPath)) {
        [ordered]@{ UserPassword = New-LabPassword; RootPassword = New-LabPassword } |
            ConvertTo-Json | Set-Content -Path $LabSecretsPath -Encoding ASCII
        Write-Host "Generated VM passwords: $LabSecretsPath" -ForegroundColor Green
    }
    $Secrets = Get-Content $LabSecretsPath -Raw | ConvertFrom-Json
    if (!$Secrets.UserPassword -or !$Secrets.RootPassword) {
        throw "UserPassword and RootPassword must both be set in $LabSecretsPath"
    }
    return $Secrets
}

function Get-LabSshPublicKey {
    # Returns the public key of the current Windows user, creating a key pair if needed.
    $KeyFile = Join-Path (Join-Path $HOME ".ssh") "id_rsa"
    if (!(Test-Path $KeyFile)) {
        Write-Host "Generating SSH Key for passwordless login..." -ForegroundColor Cyan
        New-Item -ItemType Directory -Path (Split-Path $KeyFile) -Force | Out-Null
        # PowerShell before 7.3 drops empty arguments, so they need explicit quotes
        $NoPassphrase = if ($PSVersionTable.PSVersion -lt [version]"7.3") { '""' } else { "" }
        ssh-keygen -q -t rsa -b 4096 -N $NoPassphrase -f $KeyFile | Out-Null
    }
    if (!(Test-Path "$KeyFile.pub")) {
        throw "SSH public key not found: $KeyFile.pub. Check that the Windows OpenSSH client is installed."
    }
    return (Get-Content "$KeyFile.pub" -Raw).Trim()
}

function Initialize-LabSshLogin {
    # Makes sure key login works. Only VMs created without the key need the password once.
    param ([string]$User, [string]$IP, [string[]]$SshOptions)

    $PubKey = Get-LabSshPublicKey
    ssh $SshOptions -o BatchMode=yes -o ConnectTimeout=10 "$User@$IP" "true" 2>$null
    if ($LASTEXITCODE -eq 0) { return }

    Write-Host "`n[ACTION REQUIRED] SSH key login is not set up on $IP yet." -ForegroundColor Yellow
    Write-Host "Enter the password of '$User' once (UserPassword in scripts\lab-secrets.json," -ForegroundColor Yellow
    Write-Host "or the password you set yourself if the VM is older than that file)." -ForegroundColor Yellow
    ssh -t $SshOptions "$User@$IP" "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '$PubKey' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    if ($LASTEXITCODE -ne 0) { throw "Cannot log in to $User@$IP over SSH." }
}
