// Temporary: runs the demo on the CI lab and takes the screenshots for the guide.
import { execFileSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import { chromium } from 'playwright';

const OUT = 'shots';
mkdirSync(OUT, { recursive: true });
const GITLAB = 'https://gitlab.it205.ski.ad';
const HARBOR = 'https://harbor.it205.ski.ad';
const ARGO = 'https://localhost:8080';
const APP = 'http://192.168.250.200';
const started = Date.now();
const timeline = [];
const mark = (event) => {
  timeline.push({ event, at: new Date().toISOString(), seconds: Math.round((Date.now() - started) / 1000) });
  console.log(`[${timeline.at(-1).seconds}s] ${event}`);
  writeFileSync(`${OUT}/timeline.json`, JSON.stringify(timeline, null, 1));
};
const sh = (cmd, ...args) => execFileSync(cmd, args, { encoding: 'utf8', maxBuffer: 1e8 }).trim();
const vm1 = (script) => sh('docker', 'exec', 'vm1', 'bash', '-euo', 'pipefail', '-c', script);
const kubectl = (...args) => sh('kubectl', ...args);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const secret = (value) => { console.log(`::add-mask::${value}`); return value; };
async function until(what, seconds, test) {
  const end = Date.now() + seconds * 1000;
  for (;;) {
    try { const v = await test(); if (v) return v; } catch { /* not ready yet */ }
    if (Date.now() > end) throw new Error(`TIMEOUT: ${what}`);
    await sleep(3000);
  }
}

const rootPassword = secret(vm1("sed -n 's/^Password: //p' /etc/gitlab/initial_root_password"));
const harborPassword = secret(vm1('cat /root/harbor_admin_password'));
const argoPassword = secret(Buffer.from(kubectl('-n', 'argocd', 'get', 'secret', 'argocd-initial-admin-secret',
  '-o', 'jsonpath={.data.password}'), 'base64').toString());
const token = secret(vm1("PYTHONPATH=/root/cicd python3 -c 'import setup_vm1; print(setup_vm1.gitlab_admin_token())'"));

const api = (path) => JSON.parse(vm1(`curl -fsS -H 'PRIVATE-TOKEN: ${token}' '${GITLAB}/api/v4/projects/demo%2F${path}'`));
const pipelineOf = (sha) => until('pipeline', 120, () => api(`demo-app/pipelines?sha=${sha}`)[0]);
const jobs = (id) => Object.fromEntries(api(`demo-app/pipelines/${id}/jobs`).map((j) => [j.name, j]));
const finished = (id) => until('pipeline end', 1200, () => {
  const p = api(`demo-app/pipelines/${id}`);
  return ['success', 'failed', 'canceled'].includes(p.status) && p;
});
const info = async () => (await fetch(`${APP}/api/info`, { signal: AbortSignal.timeout(5000) })).json();
const live = (version) => until(`${version} live`, 900, async () => (await info()).version === version);
const refresh = () => kubectl('-n', 'argocd', 'annotate', 'application', 'demo-app',
  'argocd.argoproj.io/refresh=normal', '--overwrite');
const settled = async () => {
  kubectl('-n', 'demo', 'rollout', 'status', 'deployment/demo-app', '--timeout=240s');
  await until('Argo CD settled', 240, () => kubectl('-n', 'argocd', 'get', 'application', 'demo-app',
    '-o', 'jsonpath={.status.sync.status}/{.status.health.status}') === 'Synced/Healthy');
};
const push = (dir, change, message) => vm1(`cd /root/${dir}; ${change}
  git -c user.name=dev -c user.email=dev@example.com commit -qam '${message}'
  git push -q origin main; git rev-parse HEAD`).split('\n').at(-1);

const browser = await chromium.launch({ channel: 'chrome' });
const context = await browser.newContext({
  ignoreHTTPSErrors: true, viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2, locale: 'en-US' });
const page = await context.newPage();
const failures = [];
// GitLab's Duo panel and Harbor's scanner notice cover what the guide is about.
// Both close buttons are at a fixed place in this window size.
async function closePanels() {
  if (await page.getByText('GitLab Duo Agentic Chat').first().isVisible()) await page.mouse.click(1379, 69);
  else if (await page.getByText('The default scanner has been installed').first().isVisible()) await page.mouse.click(1418, 16);
  else return;
  await page.waitForTimeout(1500);
}
// A missing screenshot must not stop the demo itself
async function shot(name, url, { ready, scrollTo, wait = 2500, before } = {}) {
  try {
    if (url) await page.goto(url, { waitUntil: 'domcontentloaded', timeout: 60000 });
    if (ready) await page.getByText(ready).first().waitFor({ timeout: 45000 });
    await page.waitForTimeout(wait);
    await closePanels();
    if (before) await before();
    if (scrollTo) {
      await page.getByText(scrollTo).last().evaluate((e) => e.scrollIntoView({ block: 'center' }));
      await page.waitForTimeout(800);
    }
  } catch (error) {
    failures.push(`${name}: ${error.message.split('\n')[0]}`);
  }
  await page.screenshot({ path: `${OUT}/${name}.png` }).catch((e) => failures.push(`${name}: ${e.message}`));
  console.log(`shot ${name}`);
}

async function signIn() {
  await page.goto(`${GITLAB}/users/sign_in`);
  await page.locator('#user_login, [data-testid="username-field"]').first().fill('root');
  const password = page.locator('#user_password, [data-testid="password-field"]').first();
  if (!await password.isVisible()) await page.locator('[data-testid="sign-in-button"], button[type=submit]').first().click();
  await password.fill(rootPassword);
  await page.locator('[data-testid="sign-in-button"], button[type=submit]').first().click();
  await page.waitForURL((u) => !u.pathname.includes('sign_in'), { timeout: 60000 });
  await page.goto(`${HARBOR}/account/sign-in`);
  await page.locator('#login_username').fill('admin');
  await page.locator('#login_password').fill(harborPassword);
  await page.locator('#log_in').click();
  await page.waitForURL(/harbor\/projects/, { timeout: 60000 });
  const session = await context.request.post(`${ARGO}/api/v1/session`,
    { data: { username: 'admin', password: argoPassword } });
  if (!session.ok()) throw new Error(`Argo CD sign-in: ${session.status()}`);
}

vm1(`rm -rf /root/demo-app /root/demo-deploy
  P=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(open("/etc/gitlab/initial_root_password").read().split("Password: ")[1].split()[0], safe=""))')
  for p in demo-app demo-deploy; do git clone -q "https://root:$P@gitlab.it205.ski.ad/demo/$p.git" /root/$p; done`);
const v1 = vm1('git -C /root/demo-app rev-parse HEAD').slice(0, 8);
mark(`waiting for the first version ${v1}`);
await live(v1);
await settled();
mark('first version live');
await signIn();

// Before
await shot('01-app-before', APP, { wait: 500 });
await shot('02-argocd-apps', `${ARGO}/applications`, { ready: 'demo-app', wait: 4000 });
await shot('03-gitlab-edit', `${GITLAB}/demo/demo-app/-/edit/main/src/DemoApp/Program.cs`,
  { ready: 'MapGet', wait: 5000, before: () => page.keyboard.press('Escape') });

// Act 1: a change goes live
const sha2 = push('demo-app', "sed -i 's#<h1>Demo App</h1>#<h1>Demo App v2</h1>#' src/DemoApp/Program.cs", 'Change the title to v2');
const v2 = sha2.slice(0, 8);
mark(`act1 pushed ${v2}`);
await shot('04-commit', `${GITLAB}/demo/demo-app/-/commit/${sha2}`, { ready: 'Demo App v2', scrollTo: 'Demo App v2' });
const p2 = await pipelineOf(sha2);
await until('build running', 600, () => jobs(p2.id).build.status === 'running');
await shot('05-pipeline-running', `${GITLAB}/demo/demo-app/-/pipelines/${p2.id}`, { ready: 'scan', wait: 5000 });
if ((await finished(p2.id)).status !== 'success') throw new Error('act 1 pipeline failed');
mark('act1 pipeline passed');
refresh();
const j2 = jobs(p2.id);
for (const j of Object.values(j2)) mark(`act1 job ${j.name}: ${j.status} ${Math.round(j.duration)}s`);
await shot('06-pipeline-passed', `${GITLAB}/demo/demo-app/-/pipelines/${p2.id}`, { ready: 'scan', wait: 5000 });
await live(v2);
mark('act1 new version live');
await shot('07-scan-log', `${GITLAB}/demo/demo-app/-/jobs/${j2.scan.id}`, { ready: 'Job succeeded', wait: 4000, scrollTo: /ubuntu 26\.04/ });
await settled();
mark('act1 rollout finished');
await shot('08-harbor', `${HARBOR}/harbor/projects`, { ready: 'demo', wait: 2500 });
const harborId = JSON.parse(vm1(`curl -fsS -u "admin:$(cat /root/harbor_admin_password)" '${HARBOR}/api/v2.0/projects/demo'`)).project_id;
await shot('08-harbor', `${HARBOR}/harbor/projects/${harborId}/repositories/demo-app/artifacts-tab`, { ready: v2, wait: 3000 });
const deploySha = api('demo-deploy/repository/commits?per_page=1')[0].id;
await shot('09-deploy-commit', `${GITLAB}/demo/demo-deploy/-/commit/${deploySha}`, { ready: 'newTag', scrollTo: 'newTag' });
await shot('10-argocd-app', `${ARGO}/applications/argocd/demo-app`, { ready: 'Healthy', wait: 5000 });
await shot('11-app-after', APP, { ready: 'Demo App v2', wait: 500 });

// Act 2: a vulnerable version is blocked
const sha3 = push('demo-app', "sed -i 's#</ContainerFamily>#&<ContainerBaseImage>mcr.microsoft.com/dotnet/aspnet:8.0.0</ContainerBaseImage>#' src/DemoApp/DemoApp.csproj", 'Use an outdated base image');
mark(`act2 pushed ${sha3.slice(0, 8)}`);
const p3 = await pipelineOf(sha3);
if ((await finished(p3.id)).status !== 'failed') throw new Error('act 2 was not blocked');
mark('act2 pipeline failed as intended');
const j3 = jobs(p3.id);
for (const j of Object.values(j3)) mark(`act2 job ${j.name}: ${j.status} ${Math.round(j.duration ?? 0)}s`);
await shot('12-pipeline-blocked', `${GITLAB}/demo/demo-app/-/pipelines/${p3.id}`, { ready: 'scan', wait: 5000 });
await shot('13-scan-blocked-log', `${GITLAB}/demo/demo-app/-/jobs/${j3.scan.id}`,
  { ready: 'Job failed', wait: 4000, scrollTo: /CVE-2025-55315/ });
if ((await info()).version !== v2) throw new Error('v2 is no longer live');
mark('act2 v2 is still live');
await shot('14-app-still-v2', APP, { ready: 'Demo App v2', wait: 500 });

// Act 3: a manual change is undone, then roll back
const replicas = () => kubectl('-n', 'demo', 'get', 'deployment', 'demo-app', '-o', 'jsonpath={.spec.replicas}/{.status.readyReplicas}');
const before = replicas();
kubectl('-n', 'demo', 'scale', 'deployment', 'demo-app', '--replicas=1');
mark(`act3 scaled from ${before} to 1`);
await until('self-heal', 240, () => replicas() === '2/2');
mark('act3 Argo CD restored 2 replicas');
vm1('cd /root/demo-deploy; git pull -q; git -c user.name=dev -c user.email=dev@example.com revert --no-edit HEAD >/dev/null; git push -q origin main');
mark('act3 rollback pushed');
refresh();
await live(v1);
await settled();
mark('act3 first version live again');
await shot('15-rollback-history', `${GITLAB}/demo/demo-deploy/-/commits/main`, { ready: 'Revert' });
await shot('16-app-rolled-back', APP, { wait: 500 });

await browser.close();
if (failures.length) { console.log('SCREENSHOT PROBLEMS:'); failures.forEach((f) => console.log(' ', f)); }
console.log('DEMO COMPLETE');
