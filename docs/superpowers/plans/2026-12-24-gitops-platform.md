# GitOps Platform Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 執行一次 bootstrap,即由 Argo CD 安裝並維護第三階段元件。

**Architecture:** `gitops/bootstrap` 安裝 Argo CD 與 root Application;root 渲染 `gitops/apps` chart,為每個元件產生一個 Application;各元件的 values 與 CR 放在 `gitops/platform/<元件>`。

**Tech Stack:** Argo CD、Helm、Kustomize、KinD、GitHub Actions

**Spec:** [設計文件](../specs/2026-12-24-gitops-platform-design.md)

## Global Constraints
- 不使用 `latest` / `stable`;密碼不進 Git
- MetalLB 位址池 `192.168.250.200-192.168.250.250`;APISIX 固定 `192.168.250.200`
- Kubernetes v1.31;VM2 12GB

## Review Focus
- 重跑 `install.sh`:不可覆寫既有密碼
- 從 fork 或其他分支部署:子 Application 必須跟隨同一 repo 與分支
- 關閉單一元件:只移除該元件
- Vault Pod 重啟:Kubernetes auth 自動恢復
- control-plane 帶有排除標籤:LoadBalancer 仍須可用

### Task 1: Application chart 與平台設定
- [x] 建立 `gitops/apps`(values:`repoURL`、`targetRevision`、`<元件>.enabled`)與 `gitops/platform`
- [x] `helm template` 可渲染 6 個 Application;`--set monitoring.enabled=false` 時為 5 個;`--set targetRevision=x` 時本 repo 的來源全部為 `x`

### Task 2: Bootstrap
- [x] 建立 `gitops/bootstrap/install.sh`(環境變數 `REPO_URL`、`TARGET_REVISION`)、Argo CD kustomization 與 `root-app.yaml`
- [x] `kubectl kustomize` 成功;ShellCheck 通過;重跑時 Secret 不變

### Task 3: CI
- [x] `gitops-lint`:helm lint + kubeconform
- [x] `gitops-e2e`:KinD 上全部 Application Synced / Healthy,並驗證 ESO、固定 IP、重跑 bootstrap 與 Vault 重啟

### Task 4: 文件與 VM 規格
- [x] 新增 `gitops/README.md`,更新 README、相關第三階段文件與 `lab-config.json`
