#!/bin/bash
# samples/cicd/tests/e2e.sh
# Purpose: Verify the whole loop (git push -> GitLab CI -> Harbor -> Argo CD -> browser).
#          Used by CI, where the containers "vm1" and "enterprise-lab-control-plane"
#          stand in for the two lab VMs. Expects samples/cicd in vm1:/root/cicd.
# Usage:   VM1_IP=<ip> ./e2e.sh

set -euo pipefail

BASE_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

vm1() { docker exec -i vm1 "$@"; }

retry() { # <seconds> <command...>
    local deadline=$((SECONDS + $1))
    shift
    until "$@"; do
        [ "$SECONDS" -lt "$deadline" ] || { echo "TIMEOUT: $*"; return 1; }
        sleep 5
    done
}

gateway() { docker exec enterprise-lab-control-plane curl -s -m 5 "http://192.168.250.200$1"; }

app_ready() {
    [ "$(kubectl -n argocd get application "$1" \
        -o jsonpath='{.status.sync.status}/{.status.health.status}' 2>/dev/null)" = "Synced/Healthy" ]
}

version_is() { grep -q "\"version\":\"$1\"" <<<"$(gateway /api/info)"; }
home_contains() { grep -q "$1" <<<"$(gateway /)"; }

prometheus_scrapes_app() {
    grep -q '"service":"demo-app"' <<<"$(kubectl get --raw "/api/v1/namespaces/monitoring/services/monitoring-prometheus:9090/proxy/api/v1/query?query=up%7Bnamespace%3D%22demo%22%7D%3D%3D1")"
}

set_up() {
    vm1 python3 /root/cicd/setup_vm1.py /root/credentials.env
    docker cp vm1:/root/credentials.env credentials.env
    "$BASE_DIR/setup-vm2.sh" credentials.env "$VM1_IP"
    rm credentials.env
}

echo "== Set up the sample"
set_up

echo "== Clone demo-app like a developer"
vm1 bash -s <<'SH'
set -euo pipefail
PASSWORD=$(sed -n 's/^Password: //p' /etc/gitlab/initial_root_password)
ENCODED=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$PASSWORD")
rm -rf /root/demo-app
git clone -q "https://root:$ENCODED@gitlab.it205.ski.ad/demo/demo-app.git" /root/demo-app
SH
VERSION=$(vm1 git -C /root/demo-app rev-parse --short=8 HEAD)

echo "== The initial commit goes live ($VERSION)"
retry 1200 version_is "$VERSION"
retry 180 app_ready demo-app
retry 60 app_ready gitlab-runner
home_contains "Hello from Vault"

echo "== Metrics are collected, but not public"
retry 180 prometheus_scrapes_app
if grep -q '# HELP' <<<"$(gateway /metrics)"; then echo "FAIL: /metrics is public"; exit 1; fi

echo "== The setup can be repeated"
set_up

echo "== A pushed change goes live"
vm1 bash -s <<'SH'
set -euo pipefail
cd /root/demo-app
sed -i 's#<h1>Demo App</h1>#<h1>Demo App v2</h1>#' src/DemoApp/Program.cs
git -c user.name=dev -c user.email=dev@example.com commit -qam "Change the title"
git push -q origin main
SH
VERSION=$(vm1 git -C /root/demo-app rev-parse --short=8 HEAD)
retry 1200 version_is "$VERSION"
home_contains "Demo App v2"

echo "== CI jobs have no access to the cluster"
[ "$(kubectl auth can-i list pods -n demo --as=system:serviceaccount:gitlab-runner:default || true)" = no ]

echo "ALL CHECKS PASSED"
