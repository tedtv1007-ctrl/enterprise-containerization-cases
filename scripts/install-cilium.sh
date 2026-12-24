#!/bin/bash
# scripts/install-cilium.sh
# Purpose: Automate Cilium CLI and Network Plugin installation
# Author: Gemini CLI

set -e

CILIUM_VERSION="1.20.6"
CILIUM_CLI_VERSION="v0.20.3"

echo "=========================================================="
echo " Starting Cilium (eBPF) Installation..."
echo "=========================================================="

# 1. Download Cilium CLI
echo "Step 1: Downloading Cilium CLI..."
CLI_ARCH=amd64
if [ "$(uname -m)" = "aarch64" ]; then CLI_ARCH=arm64; fi
CLI_TARBALL="cilium-linux-${CLI_ARCH}.tar.gz"
CLI_URL="https://github.com/cilium/cilium-cli/releases/download/${CILIUM_CLI_VERSION}"

DOWNLOAD_DIR=$(mktemp -d)
trap 'rm -rf "$DOWNLOAD_DIR"' EXIT
for FILE in "$CLI_TARBALL" "$CLI_TARBALL.sha256sum"; do
    curl -sSL --fail --retry 5 --retry-all-errors -o "$DOWNLOAD_DIR/$FILE" "$CLI_URL/$FILE"
done
(cd "$DOWNLOAD_DIR" && sha256sum --check "$CLI_TARBALL.sha256sum")
sudo tar xzvfC "$DOWNLOAD_DIR/$CLI_TARBALL" /usr/local/bin

# 2. Check for Kubeconfig
if [ ! -f "$HOME/.kube/config" ]; then
    echo "ERROR: Kubeconfig not found at $HOME/.kube/config."
    echo "Please ensure you have run 'kubeadm init' and set up your config first."
    exit 1
fi

# 3. Install Cilium Plugin
echo "Step 2: Deploying Cilium CNI to the cluster..."
# Untaint node for single-node setup (otherwise pods stay Pending)
kubectl taint nodes --all node-role.kubernetes.io/control-plane- || true
kubectl taint nodes --all node-role.kubernetes.io/master- || true

cilium install --version "$CILIUM_VERSION"

# 4. Wait for Ready
echo "Step 3: Waiting for Cilium components to be ready..."
cilium status --wait

echo "=========================================================="
echo " Cilium Installation Complete! Your nodes should be Ready."
echo "=========================================================="
kubectl get nodes
