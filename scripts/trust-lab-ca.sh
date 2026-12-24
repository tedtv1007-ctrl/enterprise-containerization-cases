#!/bin/bash
# scripts/trust-lab-ca.sh
# Purpose: Let a node trust the lab CA(s) and resolve the VM1 services, so that
#          containerd can pull images from Harbor without x509 errors.

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "This script must be run as root (or with sudo)"
    exit 1
fi

if [ "$#" -lt 3 ]; then
    echo "Usage: $0 <ca-dir> <vm1-ip> <fqdn> [fqdn...]"
    echo "Example: $0 ~/lab-ca 192.168.250.10 gitlab.it205.ski.ad harbor.it205.ski.ad"
    exit 1
fi

CA_DIR=$1
VM1_IP=$2
shift 2

shopt -s nullglob
CA_FILES=("$CA_DIR"/*.crt)
if [ "${#CA_FILES[@]}" -eq 0 ]; then
    echo "ERROR: No .crt files found in $CA_DIR"
    exit 1
fi

echo "[1/3] Installing ${#CA_FILES[@]} CA certificate(s)..."
install -m 0644 "${CA_FILES[@]}" /etc/pki/ca-trust/source/anchors/
update-ca-trust

echo "[2/3] Mapping $* to $VM1_IP in /etc/hosts..."
# Drop the line written by a previous run, then add the current mapping.
HOSTS_CONTENT=$(grep -v '# enterprise-lab-vm1$' /etc/hosts || true)
printf '%s\n%s %s # enterprise-lab-vm1\n' "$HOSTS_CONTENT" "$VM1_IP" "$*" > /etc/hosts

echo "[3/3] Restarting containerd to reload the trust store..."
if systemctl is-active --quiet containerd; then
    systemctl restart containerd
fi

echo "Lab CA trusted."
