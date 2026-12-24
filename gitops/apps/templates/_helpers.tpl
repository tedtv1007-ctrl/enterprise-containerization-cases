{{/*
Render one Argo CD Application.
Parameters (dict):
  root       - the top level context
  app        - the component's block in values.yaml
  name       - Application name, Helm release name and folder in gitops/platform
  namespace  - target namespace
  repo       - chart repository (or Git repository when "path" is set)
  chart/path - chart name, or chart path inside a Git repository
  config     - true to also sync gitops/platform/<name>/config
  ignoreDifferences - optional list
*/}}
{{- define "platform.application" -}}
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: {{ .name }}
  namespace: argocd
  annotations:
    argocd.argoproj.io/sync-wave: {{ .app.wave | quote }}
  finalizers:
    - resources-finalizer.argocd.argoproj.io
spec:
  project: default
  destination:
    server: https://kubernetes.default.svc
    namespace: {{ .namespace }}
  sources:
    - repoURL: {{ .repo }}
      {{- if .path }}
      path: {{ .path }}
      {{- else }}
      chart: {{ .chart }}
      {{- end }}
      targetRevision: {{ .app.version | quote }}
      helm:
        releaseName: {{ .name }}
        valueFiles:
          - $values/gitops/platform/{{ .name }}/values.yaml
    - repoURL: {{ .root.Values.repoURL }}
      targetRevision: {{ .root.Values.targetRevision | quote }}
      ref: values
    {{- if .config }}
    - repoURL: {{ .root.Values.repoURL }}
      targetRevision: {{ .root.Values.targetRevision | quote }}
      path: gitops/platform/{{ .name }}/config
    {{- end }}
  {{- with .ignoreDifferences }}
  ignoreDifferences:
    {{- toYaml . | nindent 4 }}
  {{- end }}
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - CreateNamespace=true
      - ServerSideApply=true
      - RespectIgnoreDifferences=true
    retry:
      limit: 10
      backoff:
        duration: 10s
        factor: 2
        maxDuration: 3m
{{- end }}
