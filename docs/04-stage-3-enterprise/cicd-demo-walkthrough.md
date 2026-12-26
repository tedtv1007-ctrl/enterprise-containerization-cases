# Demo 腳本:程式改動後自動掃描與部署

用三幕展示 [CI/CD 範例應用](../../samples/cicd/README.md):正常改版自動上線、有漏洞的版本被擋下、出問題時快速復原。

```text
git push → 測試 → 建置並推送 Harbor → Trivy 掃描 → 更新 demo-deploy → Argo CD 部署
                                          └─ 有可修補的 CRITICAL 漏洞 → 停止,不部署
```

> 截圖來自 2026-12-26 在 GitHub Actions 上的實際執行:以容器模擬 VM1 與 VM2,執行真實的 GitLab、Harbor、Kubernetes 與 Argo CD。截圖時以 `git push` 提交修改,下方步驟改用 GitLab 網頁操作,觸發的流程相同。版本編號每次都會不同。

| 展示內容 | 截圖環境實測時間 |
|---|---|
| 第一幕:推送後新版上線 | 約 1 分鐘(有按 Refresh) |
| 第二幕:推送後被掃描擋下 | 約 45 秒 |
| 第三幕:自動修正、復原前一版 | 約 4 秒、15 秒(有按 Refresh) |

自己的 VM 可能較慢,第一次執行還要下載映像。正式 demo 前請先完整跑過一次。

## 事前準備
1. 依 [CI/CD 範例應用](../../samples/cicd/README.md)完成安裝。
2. 登入並開好以下畫面:

| 畫面 | 位址 | 帳號與密碼 |
|---|---|---|
| 應用網頁 | `http://192.168.250.200` | 不需登入 |
| GitLab | `https://gitlab.it205.ski.ad/demo/demo-app` | [服務帳密](../01-infrastructure/hyperv-setup-guide.md) |
| Harbor | `https://harbor.it205.ski.ad` | [服務帳密](../01-infrastructure/hyperv-setup-guide.md) |
| Argo CD | `https://localhost:8080` | [登入方式](../../gitops/README.md#登入) |

3. (選用)在 PowerShell 持續顯示目前上線的版本:

```powershell
while ($true) { curl.exe -s http://192.168.250.200/api/info; ""; sleep 2 }
```

確認 Argo CD 的 Application 全部是 `Healthy` 與 `Synced`:

![Argo CD 的 Application 清單](../images/cicd-demo/02-argocd-apps.png)

記下改版前的標題與版本:

![改版前的網頁,標題為 Demo App](../images/cicd-demo/01-app-before.png)

## 第一幕:改一行程式,自動上線

### 1. 修改程式
在 GitLab 的 `demo/demo-app` 開啟 `src/DemoApp/Program.cs`,選 **Edit > Edit single file**:

![在 GitLab 編輯 Program.cs](../images/cicd-demo/03-gitlab-edit.png)

把 `<h1>Demo App</h1>` 改成 `<h1>Demo App v2</h1>`,按 **Commit changes** 提交到 `main`。

![提交內容:只改了一行標題](../images/cicd-demo/04-commit.png)

### 2. 觀察流程
開啟 **Build > Pipelines**,四個階段會依序自動執行:

![流程執行中:測試通過,正在建置](../images/cicd-demo/05-pipeline-running.png)

![流程完成:四個階段全部通過](../images/cicd-demo/06-pipeline-passed.png)

### 3. 查看掃描結果
點進 `scan`。各項目的漏洞數都是 0,所以允許部署。右側 **Job artifacts** 可下載軟體物料清單(SBOM)。

![掃描紀錄:漏洞數為 0](../images/cicd-demo/07-scan-log.png)

### 4. 查看映像與部署設定
Harbor 的 `demo/demo-app` 多了一個以提交編號為標籤的映像。掃描是在 GitLab 流程中進行,因此 Harbor 顯示 `Not Scanned` 屬正常。

![Harbor 中的新舊映像](../images/cicd-demo/08-harbor.png)

`demo/demo-deploy` 的最新提交由 CI 產生,只改了映像標籤。CI 沒有叢集權限,部署由 Argo CD 負責。

![CI 只更新 newTag](../images/cicd-demo/09-deploy-commit.png)

### 5. 自動部署
Argo CD 約每 3 分鐘檢查一次。不想等待時,在 `demo-app` 按 **Refresh**。

![Argo CD 已同步新版本](../images/cicd-demo/10-argocd-app.png)

重新整理網頁,標題與版本都更新了:

![改版後的網頁,標題為 Demo App v2](../images/cicd-demo/11-app-after.png)

## 第二幕:有漏洞的版本不會上線

1. 開啟 `src/DemoApp/DemoApp.csproj`,在 `<ContainerFamily>` 的下一行加入過時的基礎映像,提交到 `main`:

```xml
<ContainerBaseImage>mcr.microsoft.com/dotnet/aspnet:8.0.0</ContainerBaseImage>
```

2. 測試與建置都會通過,但 `scan` 失敗,`deploy` 被略過:

![流程被掃描擋下](../images/cicd-demo/12-pipeline-blocked.png)

3. 點進 `scan`,可看到 CRITICAL 漏洞(例如 `CVE-2025-55315`)與已修補的版本:

![掃描紀錄列出 CRITICAL 漏洞](../images/cicd-demo/13-scan-blocked-log.png)

4. 網站不受影響,仍是第一幕的版本:

![網頁仍為 Demo App v2](../images/cicd-demo/14-app-still-v2.png)

## 第三幕:自動修正與快速復原

### 手動改動會被改回
在 VM2 把應用縮減為 1 個 Pod,Argo CD 會自動恢復為 2 個:

```bash
kubectl -n demo scale deployment demo-app --replicas=1
```

```bash
kubectl -n demo get deployment demo-app -w
```

### 復原到前一版
在 `demo/demo-deploy` 開啟最新的 `Deploy demo-app ...` 提交,選 **Options > Revert** 並提交到 `main`,再到 Argo CD 按 **Refresh**。不需要重新建置。

![demo-deploy 的提交紀錄就是部署紀錄](../images/cicd-demo/15-rollback-history.png)

網頁回到第一版:

![網頁回到 Demo App](../images/cicd-demo/16-app-rolled-back.png)

## 結束後還原
在 `demo/demo-app` 還原(Revert)第二幕的提交,否則之後的改版都會被掃描擋下。還原會觸發新流程,並把 v2 重新上線。若要回到最初狀態,再把標題改回 `Demo App`。

## 常見提問
- **會自動升級有漏洞的套件嗎?** 不會。流程會擋下並列出已修補的版本,由開發者修改。
- **上線後才公布的漏洞會被發現嗎?** 不會。目前只在推送程式時掃描,需要另外加上定期掃描。
- **HIGH 漏洞會擋下部署嗎?** 不會,只會列在掃描紀錄中。
