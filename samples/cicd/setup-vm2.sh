#!/bin/bash
# samples/cicd/setup-vm2.sh
# Purpose: Connect the cluster to GitLab and Harbor on VM1, then let Argo CD install
#          the GitLab Runner and the demo app. Safe to re-run.
# Usage:   ./setup-vm2.sh <credentials-file> <vm1-ip>
#          The credentials file is written by setup_vm1.py.

set -euo pipefail

[ "$#" -eq 2 ] || { echo "Usage: $0 <credentials-file> <vm1-ip>"; exit 1; }
VM1_IP=$2
GITLAB=gitlab.it205.ski.ad
HARBOR=harbor.it205.ski.ad
BASE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=/dev/null
source "$1"

kubectl -n argocd get deployment argocd-server >/dev/null || {
    echo "ERROR: Argo CD not found. Run gitops/bootstrap/install.sh first."
    exit 1
}

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

apply_secret() { # <namespace> <name> <kubectl create secret args...>
    local namespace=$1 name=$2 type=$3
    shift 3
    kubectl -n "$namespace" create secret "$type" "$name" "$@" --dry-run=client -o yaml | kubectl apply -f -
}

echo "[1/4] Resolving $GITLAB and $HARBOR inside the cluster..."
kubectl -n kube-system get configmap coredns -o jsonpath='{.data.Corefile}' > "$WORK_DIR/old"
awk -v ip="$VM1_IP" -v names="$GITLAB $HARBOR" '
    /# enterprise-lab begin/ { skip = 1 }
    !skip {
        if (!done && $1 == "forward") {
            print "    # enterprise-lab begin"
            print "    hosts {"
            print "        " ip " " names
            print "        fallthrough"
            print "    }"
            print "    # enterprise-lab end"
            done = 1
        }
        print
    }
    /# enterprise-lab end/ { skip = 0 }
' "$WORK_DIR/old" > "$WORK_DIR/Corefile"
grep -q "$VM1_IP $GITLAB" "$WORK_DIR/Corefile" || { echo "ERROR: Unexpected CoreDNS configuration."; exit 1; }
if ! diff -q <(cat "$WORK_DIR/old") <(cat "$WORK_DIR/Corefile") >/dev/null; then
    kubectl -n kube-system create configmap coredns --from-file="$WORK_DIR/Corefile" \
        --dry-run=client -o yaml | kubectl replace -f -
    kubectl -n kube-system rollout restart deployment/coredns
fi
kubectl -n kube-system rollout status deployment/coredns --timeout=180s

echo "[2/4] Creating credentials..."
for namespace in gitlab-runner demo; do
    kubectl get namespace "$namespace" >/dev/null 2>&1 || kubectl create namespace "$namespace"
done
kubectl label namespace demo pod-security.kubernetes.io/enforce=restricted --overwrite
printf '%s' "$CA_BUNDLE" > "$WORK_DIR/ca.crt"
apply_secret gitlab-runner gitlab-ca generic --from-file="$GITLAB.crt=$WORK_DIR/ca.crt"
apply_secret gitlab-runner gitlab-runner-token generic \
    --from-literal=runner-token="$RUNNER_TOKEN" --from-literal=runner-registration-token=
apply_secret demo harbor-pull docker-registry --docker-server="$HARBOR" \
    --docker-username="$PULL_USER" --docker-password="$PULL_PASSWORD"
apply_secret argocd demo-deploy-repo generic \
    --from-literal=type=git --from-literal=url="https://$GITLAB/demo/demo-deploy.git" \
    --from-literal=username="$REPO_USER" --from-literal=password="$REPO_PASSWORD"
kubectl -n argocd label secret demo-deploy-repo argocd.argoproj.io/secret-type=repository --overwrite
kubectl -n argocd create configmap argocd-tls-certs-cm --from-file="$GITLAB=$WORK_DIR/ca.crt" \
    --dry-run=client -o yaml | kubectl apply --server-side --force-conflicts --field-manager=cicd-sample -f -

echo "[3/4] Writing the sample value to Vault..."
kubectl -n vault exec vault-0 -- sh -c \
    'vault kv get secret/demo-app >/dev/null 2>&1 || vault kv put secret/demo-app greeting="Hello from Vault" >/dev/null'

echo "[4/4] Creating the Argo CD Applications..."
kubectl apply -f "$BASE_DIR/argocd"
# A running Runner only reads its token at startup
if kubectl -n gitlab-runner get deployment gitlab-runner >/dev/null 2>&1; then
    kubectl -n gitlab-runner rollout restart deployment/gitlab-runner
fi

echo "Done. The first pipeline deploys the app in a few minutes:"
echo "  kubectl -n argocd get applications gitlab-runner demo-app -w"
echo "  http://192.168.250.200"
