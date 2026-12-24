<#
.SYNOPSIS
    Deploys GitLab Omnibus and Harbor Registry to Lab-VM1-Mgmt via Ansible.
    This script runs on the Windows host. It securely uploads the Ansible playbooks and certificates
    to the Linux VM, temporarily installs Ansible locally on the VM, and triggers the deployment.
#>

# Load Configuration
$ConfigPath = "$PSScriptRoot\lab-config.json"
if (!(Test-Path $ConfigPath)) { Write-Error "Configuration file not found: $ConfigPath"; exit }
$Config = Get-Content $ConfigPath | ConvertFrom-Json
. "$PSScriptRoot\lab-common.ps1"

$TargetVM = $Config.VMs | Where-Object { $_.Role -eq "Management" }
if (!$TargetVM) { Write-Error "Target VM with Role 'Management' not found in config."; exit }

$VM_IP = $TargetVM.IP
$SSH_USER = $Config.Credentials.DefaultUser

$AnsibleSrcDir = "$PSScriptRoot\../ansible"
$RemoteTmpDir = "/home/$SSH_USER/ansible-deploy"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host " GitLab & Harbor Automated Deployer (via Ansible)" -ForegroundColor Cyan
Write-Host " Target VM: $VM_IP ($SSH_USER)" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
# 1. SSH Environment Preparation
Write-Host "Cleaning up old SSH known_hosts for $VM_IP..." -ForegroundColor Gray
ssh-keygen -R $VM_IP 2>$null | Out-Null

$SSH_OPTS = @("-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null")

# 1. Provide warning regarding company certificates
$certFiles = Get-ChildItem -Path "$AnsibleSrcDir\certs" -File | Where-Object { $_.Name -ne ".gitkeep" }
if ($certFiles.Count -eq 0) {
    Write-Host "`n[INFO] No company certificates found in ansible/certs/. The deployment will automatically generate Self-Signed certificates for testing.`n" -ForegroundColor Yellow
} else {
    Write-Host "`n[INFO] Found certificates in ansible/certs/. These will be injected into the services.`n" -ForegroundColor Green
}

Write-Host "This script utilizes native Windows OpenSSH."

# 1.5 Setup SSH Key authentication
Initialize-LabSshLogin -User $SSH_USER -IP $VM_IP -SshOptions $SSH_OPTS

# 2. Cleanup and Create remote directory (in HOME, not /tmp)
Write-Host "Step 1: Preparing remote directory..."
ssh $SSH_OPTS -t $SSH_USER@$VM_IP "rm -rf $RemoteTmpDir; mkdir -p $RemoteTmpDir; chmod 700 $RemoteTmpDir"

# 3. Upload Ansible playbooks and configs
Write-Host "Step 2: Uploading Ansible Playbooks and Certs..."
scp $SSH_OPTS -r "$AnsibleSrcDir" "${SSH_USER}@${VM_IP}:$RemoteTmpDir/"
# Ensure all files within the deploy dir are secure
ssh $SSH_OPTS -t $SSH_USER@$VM_IP "chmod -R 700 $RemoteTmpDir"
# Certs still need to be accessible via /tmp/certs for omnibus installer
ssh $SSH_OPTS -t $SSH_USER@$VM_IP "sudo rm -rf /tmp/certs; sudo mkdir -p /tmp/certs; sudo cp -r $RemoteTmpDir/ansible/certs/* /tmp/certs/ 2>/dev/null || true"

# 4. Install Ansible locally on the VM
Write-Host "Step 3: Installing Ansible core on VM1..."
ssh $SSH_OPTS -t $SSH_USER@$VM_IP "sudo dnf install -y 'dnf-command(config-manager)' && sudo dnf config-manager --set-enabled crb && sudo dnf install epel-release -y -q && sudo dnf install ansible-core -y -q"

# 5. Execute Ansible Playbook
Write-Host "Step 4: Executing Ansible Playbook for GitLab and Harbor..."
Write-Host "This process will take 10-15 minutes. DO NOT close this window.`n" -ForegroundColor Yellow

# Execute playbook locally on the node (now 100% builtin dependencies)
$ansibleCmd = "cd $RemoteTmpDir/ansible && sudo ansible-playbook -i 127.0.0.1, -c local playbooks/vm1-master-setup.yml"
ssh $SSH_OPTS -t $SSH_USER@$VM_IP $ansibleCmd
$DeployFailed = ($LASTEXITCODE -ne 0)

# 6. Do not leave copies of the private keys behind
ssh $SSH_OPTS -t $SSH_USER@$VM_IP "sudo rm -rf /tmp/certs $RemoteTmpDir"
if ($DeployFailed) { Write-Error "Ansible deployment failed on $VM_IP. See the output above."; exit 1 }

Write-Host "`n==========================================================" -ForegroundColor Cyan
Write-Host " Deployment Completed!" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "Please update your Windows Host file (C:\Windows\System32\drivers\etc\hosts):"
Write-Host "$VM_IP gitlab.it205.ski.ad harbor.it205.ski.ad" -ForegroundColor Yellow
Write-Host "`nYou can then access:"
Write-Host "- GitLab: https://gitlab.it205.ski.ad  (Root Default Password: <Check VM /etc/gitlab/initial_root_password>)"
Write-Host "- Harbor: https://harbor.it205.ski.ad  (User: admin, Password: <Check VM: sudo cat /root/harbor_admin_password>)"
