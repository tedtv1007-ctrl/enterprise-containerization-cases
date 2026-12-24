#!/usr/bin/env python3
"""Prepare GitLab and Harbor on VM1 for the CI/CD sample.

Run as root on VM1. Safe to re-run while no pipeline runs: tokens are
replaced, code already in GitLab is kept.
Writes the credentials that setup-vm2.sh needs to the given file (mode 0600).

Usage: setup_vm1.py <output-file>
"""
import base64
import glob
import json
import os
import pathlib
import shlex
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, timedelta

GITLAB = "https://gitlab.it205.ski.ad"
HARBOR = "https://harbor.it205.ski.ad"
GROUP = "demo"
HARBOR_PROJECT = "demo"
CA_GLOB = "/etc/pki/ca-trust/source/anchors/*-root-ca.crt"
HARBOR_PASSWORD_FILE = "/root/harbor_admin_password"
SAMPLES = pathlib.Path(__file__).resolve().parent
TOKEN_NAME = "cicd-sample"
MAINTAINER = 40


class Api:
    def __init__(self, base, headers):
        self.base, self.headers = base, headers

    def __call__(self, method, path, body=None, ok_missing=False):
        request = urllib.request.Request(
            self.base + path,
            method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={**self.headers, "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(request, timeout=120) as response:
                data = response.read()
                return json.loads(data) if data else None
        except urllib.error.HTTPError as error:
            if ok_missing and error.code == 404:
                return None
            detail = error.read().decode(errors="replace")[:500]
            sys.exit(f"ERROR: {method} {self.base}{path} returned {error.code}: {detail}")


def quote(value):
    return urllib.parse.quote(str(value), safe="")


def gitlab_admin_token():
    """GitLab has no API to get a first token, so create a one-day token on the server."""
    code = f"""
      root = User.find_by_username!('root')
      root.personal_access_tokens.active.where(name: '{TOKEN_NAME}').each(&:revoke!)
      token = root.personal_access_tokens.create!(
        name: '{TOKEN_NAME}', scopes: ['api'], expires_at: 1.day.from_now)
      puts "TOKEN=#{{token.token}}"
    """
    result = subprocess.run(["gitlab-rails", "runner", code], stdout=subprocess.PIPE, text=True, check=False)
    for line in result.stdout.splitlines():
        if line.startswith("TOKEN="):
            return line[len("TOKEN="):]
    sys.exit("ERROR: Could not create a GitLab token with gitlab-rails.")


def ensure_project(gitlab, group_id, name, **settings):
    path = quote(f"{GROUP}/{name}")
    project = gitlab("GET", f"/projects/{path}", ok_missing=True)
    if project is None:
        project = gitlab("POST", "/projects", {
            "name": name, "path": name, "namespace_id": group_id,
            "visibility": "private", "default_branch": "main", **settings})
    return project["id"]


def require_no_running_jobs(gitlab):
    """Replacing the accounts would break a running pipeline."""
    path = quote(f"{GROUP}/demo-app")
    if gitlab("GET", f"/projects/{path}/jobs?scope[]=running", ok_missing=True):
        sys.exit(f"ERROR: A pipeline is running. Wait for it (or cancel it), then try again: "
                 f"{GITLAB}/{GROUP}/demo-app/-/pipelines")


def push_initial_code(gitlab, project_id, folder):
    if gitlab("GET", f"/projects/{project_id}/repository/branches"):
        print(f"  {folder}: already has code, keeping it.")
        return
    root = SAMPLES / folder
    skipped = {"bin", "obj"}
    files = [f for f in sorted(root.rglob("*"))
             if f.is_file() and not skipped & set(f.relative_to(root).parts)]
    gitlab("POST", f"/projects/{project_id}/repository/commits", {
        "branch": "main",
        "commit_message": "Initial commit",
        "actions": [{
            "action": "create",
            "file_path": f.relative_to(root).as_posix(),
            "encoding": "base64",
            "content": base64.b64encode(f.read_bytes().replace(b"\r\n", b"\n")).decode(),
        } for f in files],
    })
    print(f"  {folder}: pushed {len(files)} files.")


def replace_project_token(gitlab, project_id, scopes, access_level):
    """Project access token (used by CI to push to demo-deploy)."""
    for token in gitlab("GET", f"/projects/{project_id}/access_tokens?state=active"):
        if token["name"] == TOKEN_NAME:
            gitlab("DELETE", f"/projects/{project_id}/access_tokens/{token['id']}")
    return gitlab("POST", f"/projects/{project_id}/access_tokens", {
        "name": TOKEN_NAME, "scopes": scopes, "access_level": access_level,
        "expires_at": str(date.today() + timedelta(days=360))})["token"]


def replace_deploy_token(gitlab, project_id):
    """Read-only deploy token (used by Argo CD to read demo-deploy)."""
    for token in gitlab("GET", f"/projects/{project_id}/deploy_tokens?active=true"):
        if token["name"] == TOKEN_NAME:
            gitlab("DELETE", f"/projects/{project_id}/deploy_tokens/{token['id']}")
    token = gitlab("POST", f"/projects/{project_id}/deploy_tokens", {
        "name": TOKEN_NAME, "scopes": ["read_repository"]})
    return token["username"], token["token"]


def replace_runner(gitlab, group_id):
    for runner in gitlab("GET", f"/groups/{group_id}/runners?type=group_type&per_page=100"):
        if runner["description"] == TOKEN_NAME:
            gitlab("DELETE", f"/runners/{runner['id']}")
    return gitlab("POST", "/user/runners", {
        "runner_type": "group_type", "group_id": group_id,
        "description": TOKEN_NAME, "run_untagged": True})["token"]


def set_variable(gitlab, project_id, key, value, masked=True, variable_type="env_var"):
    # raw: robot account names contain "$", which GitLab would otherwise expand
    body = {"key": key, "value": value, "protected": True, "masked": masked,
            "raw": True, "variable_type": variable_type}
    gitlab("DELETE", f"/projects/{project_id}/variables/{key}", ok_missing=True)
    gitlab("POST", f"/projects/{project_id}/variables", body)


def replace_robot(harbor, name, actions):
    """Harbor robot account limited to one project."""
    project_id = harbor("GET", f"/projects/{HARBOR_PROJECT}")["project_id"]
    query = quote(f"Level=project,ProjectID={project_id}")
    for robot in harbor("GET", f"/robots?q={query}&page_size=100"):
        if robot["name"].endswith(f"+{name}"):
            harbor("DELETE", f"/robots/{robot['id']}")
    robot = harbor("POST", "/robots", {
        "name": name, "level": "project", "duration": 360, "disable": False,
        "permissions": [{
            "kind": "project", "namespace": HARBOR_PROJECT,
            "access": [{"resource": "repository", "action": a} for a in actions]}]})
    return robot["name"], robot["secret"]


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    ca_files = sorted(glob.glob(CA_GLOB))
    if not ca_files:
        sys.exit(f"ERROR: No CA certificate matches {CA_GLOB}. Run deploy-vm1-services.ps1 first.")
    ca_bundle = "".join(pathlib.Path(f).read_text().strip() + "\n" for f in ca_files)

    print("[1/4] Creating a temporary GitLab admin token (takes about a minute)...")
    gitlab = Api(GITLAB + "/api/v4", {"PRIVATE-TOKEN": gitlab_admin_token()})
    try:
        require_no_running_jobs(gitlab)

        print("[2/4] Preparing the Harbor project and robot accounts...")
        password = pathlib.Path(HARBOR_PASSWORD_FILE).read_text().strip()
        basic = base64.b64encode(f"admin:{password}".encode()).decode()
        harbor = Api(HARBOR + "/api/v2.0", {"Authorization": f"Basic {basic}"})
        if not harbor("GET", f"/projects?name={HARBOR_PROJECT}"):
            harbor("POST", "/projects", {"project_name": HARBOR_PROJECT, "metadata": {"public": "false"}})
        push_user, push_password = replace_robot(harbor, "ci", ["pull", "push"])
        pull_user, pull_password = replace_robot(harbor, "k8s", ["pull"])

        print("[3/4] Preparing the GitLab projects, tokens and runner...")
        group = gitlab("GET", f"/groups/{GROUP}", ok_missing=True) or gitlab(
            "POST", "/groups", {"name": GROUP, "path": GROUP, "visibility": "private"})
        app = ensure_project(gitlab, group["id"], "demo-app")
        deploy = ensure_project(gitlab, group["id"], "demo-deploy", builds_access_level="disabled")
        runner_token = replace_runner(gitlab, group["id"])
        repo_user, repo_password = replace_deploy_token(gitlab, deploy)
        set_variable(gitlab, app, "LAB_CA", ca_bundle, masked=False, variable_type="file")
        set_variable(gitlab, app, "HARBOR_USER", push_user, masked=False)
        set_variable(gitlab, app, "HARBOR_PASSWORD", push_password)
        # main is protected, so only a maintainer can push the new image tag
        set_variable(gitlab, app, "DEPLOY_TOKEN",
                     replace_project_token(gitlab, deploy, ["write_repository"], MAINTAINER))

        print("[4/4] Pushing the sample code...")
        push_initial_code(gitlab, deploy, "demo-deploy")
        push_initial_code(gitlab, app, "demo-app")
    finally:
        gitlab("DELETE", "/personal_access_tokens/self")

    values = {
        "RUNNER_TOKEN": runner_token,
        "REPO_USER": repo_user, "REPO_PASSWORD": repo_password,
        "PULL_USER": pull_user, "PULL_PASSWORD": pull_password,
        "CA_BUNDLE": ca_bundle,
    }
    descriptor = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(descriptor, 0o600)
    with os.fdopen(descriptor, "w") as output:
        output.writelines(f"{key}={shlex.quote(value)}\n" for key, value in values.items())
    print(f"Done. Credentials for VM2: {sys.argv[1]}")


if __name__ == "__main__":
    main()
