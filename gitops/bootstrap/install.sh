#!/bin/bash
# gitops/bootstrap/install.sh
# Purpose: Install Argo CD and hand the platform over to it (run once, safe to re-run).
# Usage:   ./install.sh
#          REPO_URL=https://github.com/you/fork.git TARGET_REVISION=my-branch ./install.sh

set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/tedtv1007-ctrl/enterprise-containerization-cases.git}"
TARGET_REVISION="${TARGET_REVISION:-main}"
BASE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

random_password() {
    od -An -N24 -tx1 /dev/urandom | tr -d ' \n'
}

ensure_namespace() {
    kubectl get namespace "$1" >/dev/null 2>&1 || kubectl create namespace "$1"
}

# ensure_secret <namespace> <name> <kubectl create secret args...>
# Existing secrets are kept, so running this script again never rotates passwords.
ensure_secret() {
    local namespace=$1 name=$2
    shift 2
    ensure_namespace "$namespace"
    if kubectl -n "$namespace" get secret "$name" >/dev/null 2>&1; then
        echo "Secret $namespace/$name already exists, keeping it."
    else
        kubectl -n "$namespace" create secret generic "$name" "$@"
    fi
}

echo "[1/3] Creating platform secrets..."
ensure_secret vault vault-root-token --from-literal=token="$(random_password)"
ensure_secret apisix apisix-admin-credentials \
    --from-literal=admin="$(random_password)" --from-literal=viewer="$(random_password)"
ensure_secret monitoring grafana-admin \
    --from-literal=admin-user=admin --from-literal=admin-password="$(random_password)"

echo "[2/3] Installing Argo CD..."
ensure_namespace argocd
kubectl apply --server-side --force-conflicts -k "$BASE_DIR"
kubectl -n argocd rollout status deployment/argocd-redis --timeout=300s
kubectl -n argocd rollout status deployment/argocd-repo-server --timeout=300s
kubectl -n argocd rollout status deployment/argocd-server --timeout=300s
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s

echo "[3/3] Creating root Application ($REPO_URL @ $TARGET_REVISION)..."
ROOT_APP=$(<"$BASE_DIR/root-app.yaml")
ROOT_APP=${ROOT_APP//__REPO_URL__/"$REPO_URL"}
ROOT_APP=${ROOT_APP//__TARGET_REVISION__/"$TARGET_REVISION"}
kubectl apply -f - <<<"$ROOT_APP"

echo "Argo CD now installs the platform. Watch progress with:"
echo "  kubectl -n argocd get applications -w"
