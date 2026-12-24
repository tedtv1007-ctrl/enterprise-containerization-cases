# GitOps 平台

執行一次 `bootstrap/install.sh` 後,由 Argo CD 安裝並持續同步第三階段元件。之後要變更平台,修改本目錄並推送到 `main` 即可。

```text
gitops/
├── bootstrap/   # 安裝 Argo CD 與 root Application
├── apps/        # 每個元件一個 Application (App-of-Apps)
└── platform/    # 各元件的 Helm values 與設定
```

| 順序 | 元件 | Namespace | 用途 |
|---|---|---|---|
| 0 | local-path-provisioner | `local-path-storage` | 預設 StorageClass |
| 1 | MetalLB | `metallb-system` | LoadBalancer IP:`192.168.250.200-250` |
| 2 | Vault(開發模式) | `vault` | 密鑰來源 |
| 3 | External Secrets | `external-secrets` | 將 Vault 密鑰同步為 K8S Secret |
| 4 | APISIX | `apisix` | 入口,固定 IP `192.168.250.200` |
| 5 | Prometheus + Grafana | `monitoring` | 監控 |

## 安裝
前提:VM2 已完成 `kubeadm init` 與 `install-cilium.sh`、記憶體 12GB、可連外網。

```bash
./gitops/bootstrap/install.sh
kubectl -n argocd get applications -w
```

全部顯示 `Synced` / `Healthy` 即完成。腳本可重複執行,不會更動既有密碼。

從 fork 或其他分支部署:

```bash
REPO_URL=https://github.com/you/your-fork.git TARGET_REVISION=my-branch ./gitops/bootstrap/install.sh
```

## 登入
Argo CD(`admin`,`https://localhost:8080`):

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n argocd port-forward svc/argocd-server 8080:443
```

Grafana(`admin`,`http://localhost:3000`):

```bash
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
```

## 關閉元件
在 [apps/values.yaml](./apps/values.yaml) 將該元件的 `enabled` 改為 `false` 並推送,Argo CD 會移除它。記憶體不足時,優先關閉 `monitoring`。

## 使用 Vault 密鑰
寫入:

```bash
kubectl -n vault exec vault-0 -- vault kv put secret/app1 db_pass=change-me
```

同步為 K8S Secret:

```yaml
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: my-app-db-password
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: vault-backend
    kind: ClusterSecretStore
  target:
    name: db-password
  data:
    - secretKey: password
      remoteRef:
        key: app1
        property: db_pass
```

## 範例應用
平台就緒後,可接著部署 [CI/CD 範例應用](../samples/cicd/README.md):推送程式到 GitLab 後自動上線。

## 限制
- **Vault 是開發模式**:資料只在記憶體,Pod 重啟後密鑰全部消失,需重新寫入。不可用於正式環境。
- **APISIX 不使用 etcd**:路由一律以 `Ingress` 或 `ApisixRoute` 定義;直接用 Admin API 建立的路由會遺失。
- **Cilium 與 Argo CD 本身不受 Argo CD 管理**:升級 Argo CD 時,修改 `bootstrap/kustomization.yaml` 的版本並重跑腳本。
