#!/bin/bash
# samples/cicd/tests/e2e.sh
# Purpose: Verify the whole loop (git push -> GitLab CI -> Harbor -> Argo CD -> browser),
#          and that bad versions and manual cluster changes do not reach the users.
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

harbor_healthy() {
    [ "$(vm1 curl -s -m 10 https://harbor.it205.ski.ad/api/v2.0/health | jq -r .status)" = healthy ]
}

prometheus_scrapes_app() {
    grep -q '"service":"demo-app"' <<<"$(kubectl get --raw "/api/v1/namespaces/monitoring/services/monitoring-prometheus:9090/proxy/api/v1/query?query=up%7Bnamespace%3D%22demo%22%7D%3D%3D1")"
}

gitlab() { # <path below the project API>
    vm1 curl -fsS -H "PRIVATE-TOKEN: $TOKEN" "https://gitlab.it205.ski.ad/api/v4/projects/demo%2F$1"
}

pipeline() { gitlab "demo-app/pipelines?sha=$1" | jq -r ".[0].$2 // empty"; }
pipeline_failed() { [ "$(pipeline "$1" status)" = failed ]; }
deployed_tag() { gitlab "demo-deploy/repository/files/kustomization.yaml/raw?ref=main" | sed -n 's/^ *newTag: "\(.*\)"$/\1/p'; }

replicas_are() {
    [ "$(kubectl -n demo get deployment demo-app -o jsonpath='{.spec.replicas}/{.status.readyReplicas}')" = "$1/$1" ]
}

expect_blocked() { # <job results> <failed job> <text in its log>
    local sha jobs id
    sha=$(vm1 git -C /root/demo-app rev-parse HEAD)
    retry 1200 pipeline_failed "$sha"
    jobs=$(gitlab "demo-app/pipelines/$(pipeline "$sha" id)/jobs")
    [ "$(jq -r 'map("\(.name)=\(.status)") | sort | join(" ")' <<<"$jobs")" = "$1" ] ||
        { echo "FAIL: unexpected job results"; jq -r '.[] | "\(.name)=\(.status)"' <<<"$jobs"; return 1; }
    # The job must fail for the expected reason, not because of e.g. a network error
    id=$(jq -r ".[] | select(.name == \"$2\") | .id" <<<"$jobs")
    grep -q "$3" <<<"$(gitlab "demo-app/jobs/$id/trace")" || { echo "FAIL: no '$3' in the $2 log"; return 1; }
    # Argo CD deploys only what demo-deploy says, so an unchanged tag means nothing goes live
    [ "$(deployed_tag)" = "$VERSION" ] || { echo "FAIL: demo-deploy was changed"; return 1; }
    version_is "$VERSION" || { echo "FAIL: $VERSION is no longer live"; return 1; }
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

echo "== Harbor comes back after a Docker restart, as after a reboot"
vm1 systemctl restart docker
retry 180 harbor_healthy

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
# Old and new pods both answer until the rolling update is done
kubectl -n demo rollout status deployment/demo-app --timeout=180s
retry 60 home_contains "Demo App v2"

echo "== CI jobs have no access to the cluster"
[ "$(kubectl auth can-i list pods -n demo --as=system:serviceaccount:gitlab-runner:default || true)" = no ]

echo "== A manual change in the cluster is reverted"
retry 180 replicas_are 2
kubectl -n demo scale deployment demo-app --replicas=1
retry 180 replicas_are 2

TOKEN=$(vm1 env PYTHONPATH=/root/cicd python3 -c 'import setup_vm1; print(setup_vm1.gitlab_admin_token())')
[ "$(deployed_tag)" = "$VERSION" ]

echo "== A version with a failing test does not go live"
vm1 bash -s <<'SH'
set -euo pipefail
cd /root/demo-app
sed -i 's/WebUtility.HtmlEncode(info.Greeting)/info.Greeting/' src/DemoApp/Program.cs
git -c user.name=dev -c user.email=dev@example.com commit -qam "Forget to encode the greeting"
git push -q origin main
SH
expect_blocked "build=skipped deploy=skipped scan=skipped test=failed" test "AppTests.Home_page_encodes_the_greeting"

echo "== A version with a critical vulnerability does not go live"
vm1 bash -s <<'SH'
set -euo pipefail
cd /root/demo-app
git -c user.name=dev -c user.email=dev@example.com revert --no-edit HEAD >/dev/null
sed -i 's#</ContainerFamily>#&<ContainerBaseImage>mcr.microsoft.com/dotnet/aspnet:8.0.0</ContainerBaseImage>#' src/DemoApp/DemoApp.csproj
git -c user.name=dev -c user.email=dev@example.com commit -qam "Use an outdated base image"
git push -q origin main
SH
expect_blocked "build=success deploy=skipped scan=failed test=success" scan "CVE-2025-55315"

echo "ALL CHECKS PASSED"
