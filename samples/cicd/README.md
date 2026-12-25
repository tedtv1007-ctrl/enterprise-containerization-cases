# CI/CD 範例應用

推送程式到 GitLab 後,自動測試、建置、掃描並部署到 Kubernetes。

```text
git push → 測試 → 建置並推送 Harbor → Trivy 掃描 → 更新 demo-deploy 的映像標籤
                                                          ↓
      瀏覽器 ← APISIX ← K8s 從 Harbor 拉取映像 ← Argo CD 同步 demo-deploy
```

| 路徑 | 用途 |
|---|---|
| `demo-app/` | .NET 11 應用、測試與 `.gitlab-ci.yml`,會推送為 GitLab 專案 `demo/demo-app` |
| `demo-deploy/` | Kubernetes manifest,會推送為 GitLab 專案 `demo/demo-deploy` |
| `argocd/` | GitLab Runner 與範例應用的 Argo CD Application |
| `setup_vm1.py` | 建立 GitLab 專案、Runner、權杖與 Harbor 機器人帳號 |
| `setup-vm2.sh` | 設定叢集 DNS、CA 信任與 Secret,並建立 Application |

## 安裝
前提:VM1 已裝好 GitLab 與 Harbor,VM2 已裝好 [GitOps 平台](../../gitops/README.md) 且全部 `Synced` / `Healthy`。

在 Windows 主機的 repo 根目錄執行:

```powershell
.\scripts\deploy-cicd-sample.ps1
```

第一次流程需要幾分鐘,完成前 `demo-app` 的 Pod 會顯示 `ImagePullBackOff`,屬正常現象。完成後開啟 `http://192.168.250.200`。

腳本可重複執行(需等執行中的流程結束):權杖會換新,GitLab 內已有的程式碼不會被覆寫。權杖約一年到期,到期前重跑即可。

## 試著改版
1. 在 GitLab 開啟 `demo/demo-app`,修改 `src/DemoApp/Program.cs` 的標題並提交到 `main`。
2. 在 **Build > Pipelines** 觀察流程。
3. Argo CD 約每 3 分鐘檢查一次,之後重新整理網頁即可看到新標題與版本。

復原到前一版:在 `demo/demo-deploy` 還原(Revert)最後一個提交。

## 安全設計
- Runner 不使用特權模式,.NET SDK 直接產生並推送映像,不需要 Docker。
- CI 沒有叢集權限,只能修改 `demo-deploy`。
- 有可修補的 CRITICAL 漏洞時停止部署;SBOM 保存在 `scan` 工作的 Artifacts。
- Harbor 的 CI 帳號只能存取 `demo` 專案,叢集使用的帳號只能拉取。
- 應用以非 root、唯讀檔案系統執行,`/metrics` 不對外開放。

## 限制
- 修改 Vault 的訊息:`kubectl -n vault exec vault-0 -- vault kv put secret/demo-app greeting="..."`,約 1 分鐘後同步。再重啟應用即可生效:`kubectl -n demo rollout restart deployment/demo-app`。
- 平台關閉 `monitoring` 時,需從 `demo-deploy/kustomization.yaml` 移除 `service-monitor.yaml`。

## 其他語言
沒有 SDK 內建建置功能的語言,可改用 rootless BuildKit 搭配 Dockerfile。它不需要特權模式,但必須放寬 Pod 的 seccomp 限制,見 [BuildKit 官方說明](https://github.com/moby/buildkit/blob/master/docs/rootless.md)。
