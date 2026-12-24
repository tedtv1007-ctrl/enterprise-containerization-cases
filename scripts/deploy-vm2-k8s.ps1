<#
.SYNOPSIS
    Deploys Kubernetes Node components to Lab-VM2-K8S.
    This version bypasses Ansible for maximum reliability on Rocky Linux 10.
#>

# Load Configuration
$ConfigPath = "$PSScriptRoot\lab-config.json"
if (!(Test-Path $ConfigPath)) { Write-Error "Configuration file not found: $ConfigPath"; exit }
$Config = Get-Content $ConfigPath | ConvertFrom-Json
. "$PSScriptRoot\lab-common.ps1"

$TargetVM = $Config.VMs | Where-Object { $_.Role -eq "K8S-Node" }
if (!$TargetVM) { Write-Error "Target VM with Role 'K8S-Node' not found in config."; exit }

$MgmtVM = $Config.VMs | Where-Object { $_.Role -eq "Management" }
if (!$MgmtVM) { Write-Error "VM with Role 'Management' not found in config."; exit }

$VM_IP = $TargetVM.IP
$MGMT_IP = $MgmtVM.IP
$LAB_FQDNS = "gitlab.it205.ski.ad harbor.it205.ski.ad"
$SSH_USER = $Config.Credentials.DefaultUser
$BootstrapScript = "$PSScriptRoot\bootstrap-k8s-rocky.sh"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " K8S Node Automated Deployer (Fast Bootstrap)" -ForegroundColor Cyan
Write-Host " Target VM: $VM_IP ($SSH_USER)" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

$SSH_OPTS = @("-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null")

Initialize-LabSshLogin -User $SSH_USER -IP $VM_IP -SshOptions $SSH_OPTS

# 1. Upload Bootstrap Scripts
Write-Host "Step 1: Uploading Bootstrap and Cilium scripts..." -ForegroundColor Cyan
scp $SSH_OPTS "$BootstrapScript" "${SSH_USER}@${VM_IP}:~/bootstrap-k8s.sh"
scp $SSH_OPTS "$PSScriptRoot\install-cilium.sh" "${SSH_USER}@${VM_IP}:~/install-cilium.sh"

# 2. Execute Bootstrap Script
Write-Host "Step 2: Executing K8S Bootstrap (this may take 2-3 minutes)..." -ForegroundColor Cyan
# Fix potential CRLF issues and execute bootstrap
$remoteCmd = "sed -i 's/\r$//' ~/bootstrap-k8s.sh ~/install-cilium.sh && chmod +x ~/bootstrap-k8s.sh ~/install-cilium.sh && sudo bash ~/bootstrap-k8s.sh"
ssh $SSH_OPTS -t $SSH_USER@$VM_IP $remoteCmd
if ($LASTEXITCODE -ne 0) { Write-Error "K8S Bootstrap failed on $VM_IP."; exit 1 }

# 3. Trust the CA(s) used by GitLab & Harbor, so containerd can pull from Harbor
Write-Host "Step 3: Trusting the VM1 Root CA on the K8S node..." -ForegroundColor Cyan
$LocalCaDir = Join-Path ([System.IO.Path]::GetTempPath()) "enterprise-lab-ca"
if (Test-Path $LocalCaDir) { Remove-Item -Path $LocalCaDir -Recurse -Force }
New-Item -ItemType Directory -Path $LocalCaDir | Out-Null

scp $SSH_OPTS "${SSH_USER}@${MGMT_IP}:/etc/pki/ca-trust/source/anchors/*-root-ca.crt" "$LocalCaDir"
$CaFiles = @(Get-ChildItem -Path $LocalCaDir -Filter "*.crt" -File)
$CaTrusted = $false
if ($CaFiles.Count -gt 0) {
    ssh $SSH_OPTS $SSH_USER@$VM_IP "rm -rf ~/lab-ca && mkdir -p ~/lab-ca"
    foreach ($CaFile in $CaFiles) {
        scp $SSH_OPTS $CaFile.FullName "${SSH_USER}@${VM_IP}:~/lab-ca/"
    }
    scp $SSH_OPTS "$PSScriptRoot\trust-lab-ca.sh" "${SSH_USER}@${VM_IP}:~/trust-lab-ca.sh"
    ssh $SSH_OPTS -t $SSH_USER@$VM_IP "sed -i 's/\r$//' ~/trust-lab-ca.sh && sudo bash ~/trust-lab-ca.sh ~/lab-ca $MGMT_IP $LAB_FQDNS"
    $CaTrusted = ($LASTEXITCODE -eq 0)
}
if (!$CaTrusted) {
    Write-Warning "The Root CA from VM1 ($MGMT_IP) was not installed on VM2. Pulling images from Harbor will fail with x509 errors. Run deploy-vm1-services.ps1 first, then run this script again."
}

Write-Host "`n==========================================================" -ForegroundColor Cyan
Write-Host " K8S Node Preparation Completed!" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Next Step: You can now initialize the cluster on VM2."
Write-Host "Log into VM2: ssh sysadmin@$VM_IP" -ForegroundColor Yellow
Write-Host "And run: sudo kubeadm init --pod-network-cidr=10.244.0.0/16" -ForegroundColor Yellow
