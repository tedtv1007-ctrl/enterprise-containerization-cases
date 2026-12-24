# CI/CD 範例應用設計

狀態:已核准(2026-12-24)

## 目的
推送程式到 VM1 的 GitLab 後,自動測試、建置、掃描並部署到 VM2,在 `http://192.168.250.200` 看到新版本。

## 做法比較
| 做法 | 取捨 |
|---|---|
| **.NET SDK 直接產生映像(採用)** | 不需 Docker、特權或 root 建置服務;只適用 .NET |
| Rootless BuildKit + Dockerfile | 適用任何語言;需放寬 Pod 的 seccomp 限制 |
| Kaniko | 上游已封存,不採用 |

## 組成
- `demo-app`(GitLab):.NET 11 Web 應用、單元測試、`.gitlab-ci.yml`。
- `demo-deploy`(GitLab):Kustomize manifest;CI 只更新映像標籤。
- GitLab Runner:Kubernetes executor,非特權,由 Argo CD 安裝。
- `setup_vm1.py`:建立 GitLab 群組與專案、Runner、權杖,以及 Harbor 專案與機器人帳號。
- `setup-vm2.sh`:叢集 DNS、CA 信任、Secret、Argo CD Application。

## 規則
- CI 沒有叢集權限;部署一律經由 `demo-deploy` 與 Argo CD。
- 密碼與權杖不進 Git;腳本重跑時會換發權杖,但不覆寫 GitLab 內已有的程式碼。
- 有可修補的 CRITICAL 漏洞時停止部署,並產生 SBOM。
- 不放進平台的 root Application:平台在 VM1 未啟動時仍須能重建。

## 一併修正
GitLab 與 Harbor 都使用 VM1 的 80/443,Harbor 會安裝失敗。改由 GitLab 內建的 nginx 接收 443,再依網域轉送到 Harbor 的 8443,對外網址不變。

## 驗證
CI 以 Rocky Linux 9 容器模擬 VM1,用正式的 playbook 安裝 GitLab 與 Harbor,再以 KinD 模擬 VM2,跑完「推送 → 上線 → 修改 → 再上線」,並確認測試失敗或含嚴重漏洞的版本不會上線、手動修改叢集會被還原。Hyper-V 與 Windows 端的 PowerShell 需實機驗證。
