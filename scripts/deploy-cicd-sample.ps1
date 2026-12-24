<#
.SYNOPSIS
    Connects GitLab, Harbor and Kubernetes, and deploys the CI/CD sample (samples/cicd).
    Requires deploy-vm1-services.ps1, deploy-vm2-k8s.ps1 and gitops/bootstrap/install.sh to be done.
    Safe to re-run: tokens are replaced, code already in GitLab is kept.
#>

# Load Configuration
$ConfigPath = "$PSScriptRoot\lab-config.json"
if (!(Test-Path $ConfigPath)) { Write-Error "Configuration file not found: $ConfigPath"; exit 1 }
$Config = Get-Content $ConfigPath | ConvertFrom-Json
. "$PSScriptRoot\lab-common.ps1"

$MgmtVM = $Config.VMs | Where-Object { $_.Role -eq "Management" }
$K8sVM = $Config.VMs | Where-Object { $_.Role -eq "K8S-Node" }
if (!$MgmtVM -or !$K8sVM) { Write-Error "VMs with the roles 'Management' and 'K8S-Node' are required in the config."; exit 1 }

$SSH_USER = $Config.Credentials.DefaultUser
$VM1 = "$SSH_USER@$($MgmtVM.IP)"
$VM2 = "$SSH_USER@$($K8sVM.IP)"
$SSH_OPTS = @("-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null")
$SampleDir = "$PSScriptRoot\..\samples\cicd"
$LocalTmp = Join-Path ([System.IO.Path]::GetTempPath()) ("cicd-sample-" + [guid]::NewGuid())

foreach ($IP in $MgmtVM.IP, $K8sVM.IP) {
    Initialize-LabSshLogin -User $SSH_USER -IP $IP -SshOptions $SSH_OPTS
}

function Invoke-Step([string]$Message, [scriptblock]$Action) {
    Write-Host $Message -ForegroundColor Cyan
    & $Action
    if ($LASTEXITCODE -ne 0) { throw "Failed: $Message" }
}

$Failed = $false
New-Item -ItemType Directory -Path $LocalTmp | Out-Null
try {
    Invoke-Step "Step 1: Uploading the sample to both VMs..." {
        foreach ($VM in $VM1, $VM2) {
            ssh $SSH_OPTS $VM "rm -rf ~/cicd-sample && mkdir -m 700 ~/cicd-sample"
            if ($LASTEXITCODE -eq 0) { scp $SSH_OPTS -r $SampleDir "${VM}:cicd-sample/" }
            if ($LASTEXITCODE -ne 0) { break }
        }
    }
    Invoke-Step "Step 2: Preparing GitLab and Harbor on VM1..." {
        ssh $SSH_OPTS -t $VM1 "cd ~/cicd-sample && sudo python3 cicd/setup_vm1.py credentials.env && sudo chown `$USER credentials.env"
    }
    Invoke-Step "Step 3: Transferring the credentials to VM2..." {
        scp $SSH_OPTS "${VM1}:cicd-sample/credentials.env" "$LocalTmp"
        if ($LASTEXITCODE -eq 0) { scp $SSH_OPTS (Join-Path $LocalTmp "credentials.env") "${VM2}:cicd-sample/" }
    }
    Invoke-Step "Step 4: Connecting the cluster on VM2..." {
        ssh $SSH_OPTS -t $VM2 "cd ~/cicd-sample && sed -i 's/\r`$//' cicd/setup-vm2.sh && bash cicd/setup-vm2.sh credentials.env $($MgmtVM.IP)"
    }
} catch {
    $Failed = $true
    Write-Host "ERROR: $_" -ForegroundColor Red
} finally {
    # Do not leave copies of the credentials behind
    Remove-Item -Path $LocalTmp -Recurse -Force
    foreach ($VM in $VM1, $VM2) { ssh $SSH_OPTS $VM "rm -rf ~/cicd-sample" }
}
if ($Failed) { exit 1 }

Write-Host "`nDone. The first pipeline takes a few minutes." -ForegroundColor Green
Write-Host "- Pipeline: https://gitlab.it205.ski.ad/demo/demo-app/-/pipelines"
Write-Host "- App:      http://192.168.250.200"
