# GitOps 平台目錄設計

狀態:已核准(2026-12-24)

## 目的
讓第三階段元件由 Argo CD 自動安裝並持續同步,取代文件中逐一手動執行的 `helm install`,使叢集可重建(Issue 2)。

## 做法比較
| 做法 | 取捨 |
|---|---|
| **Argo CD 讀 GitHub 上的本 repo(採用)** | 公開 repo 不需憑證,VM1 未啟動也能重建;VM2 需能連外網 |
| Argo CD 讀 VM1 的 GitLab | 較貼近企業內網;需先建立鏡像、憑證與 CA 信任,且依賴 VM1 |

## 範圍
依序安裝:local-path-provisioner → MetalLB → Vault → ESO → APISIX → Prometheus + Grafana。

不包含:Falco、Velero、GitLab Runner、範例應用。Cilium 仍由 `install-cilium.sh` 安裝,因為 Argo CD 需要網路才能啟動。

## 規則
- 所有 chart 與映像版本固定,不使用 `latest` 或 `stable`。
- 密碼不進 Git;由 bootstrap 腳本隨機產生 Secret。
- 每個元件可用 `gitops/apps/values.yaml` 的 `enabled` 單獨關閉。
- VM2 記憶體 12GB,Windows 主機建議 24GB 以上。

## 實作時的決定
- `gitops/apps` 是小型 Helm chart:集中管理 repo 位址、分支與開關,CI 也能指向 PR 的分支。
- APISIX 採 API-driven standalone 模式,不裝 etcd:chart 內建的 etcd 只有 `bitnamilegacy/etcd:latest`,違反版本固定規則。
- MetalLB 設 `ignoreExcludeLB: true`:kubeadm 會替 control-plane 節點加上排除標籤,單節點叢集預設不會宣告 IP。
- Vault 資料存在磁碟(Raft,單節點),由 `postStart` 初始化、解封並設定 Kubernetes auth。解封金鑰與資料同在一顆磁碟,僅適合實驗室。

## 驗證
CI 檢查 manifest,並在 KinD(+ Cilium)上從零執行 bootstrap,確認所有 Application 為 Synced / Healthy、ESO 能同步 Vault 密鑰、APISIX 取得固定 IP。
