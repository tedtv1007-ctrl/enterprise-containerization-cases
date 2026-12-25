#!/bin/bash
# gitops/tests/e2e.sh
# Purpose: Verify a freshly bootstrapped platform (used by CI on KinD).

set -euo pipefail

BASE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
APPS=(root local-path-provisioner metallb vault external-secrets apisix monitoring)

# retry <seconds> <command...>
retry() {
    local deadline=$((SECONDS + $1))
    shift
    until "$@"; do
        [ "$SECONDS" -lt "$deadline" ] || { echo "TIMEOUT: $*"; return 1; }
        sleep 5
    done
}

app_ready() {
    [ "$(kubectl -n argocd get application "$1" \
        -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null)" = "Synced/Healthy" ]
}

secret_value_is() {
    [ "$(kubectl -n default get secret e2e -o jsonpath='{.data.value}' 2>/dev/null | base64 -d)" = "$1" ]
}

vault_value_is() {
    [ "$(kubectl -n vault exec vault-0 -- vault kv get -field=value secret/e2e 2>/dev/null)" = "$1" ]
}

store_ready() {
    kubectl wait clustersecretstore/vault-backend --for=condition=Ready --timeout=5s >/dev/null 2>&1
}

gateway_answers() {
    # APISIX replies 404 when no route matches, which proves the LoadBalancer IP works
    [ "$(docker exec enterprise-lab-control-plane curl -s -m 5 -o /dev/null -w '%{http_code}' "http://$1")" = 404 ]
}

echo "== All Applications are Synced and Healthy"
for app in "${APPS[@]:1}" root; do
    retry 900 app_ready "$app"
    echo "ok: $app"
done

echo "== They stay in sync (no self-heal loop)"
sleep 60
for app in "${APPS[@]}"; do
    app_ready "$app" || { echo "FAIL: $app drifted"; exit 1; }
done

echo "== APISIX has its fixed IP"
IP=$(kubectl -n apisix get service apisix-gateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
[ "$IP" = 192.168.250.200 ] || { echo "FAIL: got '$IP'"; exit 1; }
retry 60 gateway_answers "$IP"

echo "== Prometheus storage is bound"
[ "$(kubectl -n monitoring get pvc -o jsonpath='{.items[*].status.phase}')" = Bound ]

echo "== External Secrets reads from Vault"
kubectl -n vault exec vault-0 -- vault kv put secret/e2e value=first >/dev/null
kubectl apply -f - <<'YAML'
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: e2e
  namespace: default
spec:
  refreshInterval: 5s
  secretStoreRef:
    name: vault-backend
    kind: ClusterSecretStore
  data:
    - secretKey: value
      remoteRef:
        key: e2e
        property: value
YAML
retry 60 secret_value_is first

echo "== Vault keeps its secrets after a restart"
kubectl -n vault delete pod vault-0
retry 180 vault_value_is first
kubectl -n vault exec vault-0 -- vault kv put secret/e2e value=second >/dev/null
retry 180 secret_value_is second
retry 180 store_ready
kubectl -n default delete externalsecret e2e

echo "== Re-running bootstrap keeps the passwords"
BEFORE=$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data}')
"$BASE_DIR/bootstrap/install.sh" >/dev/null
[ "$BEFORE" = "$(kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data}')" ]

echo "ALL CHECKS PASSED"
