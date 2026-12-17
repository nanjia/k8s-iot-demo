# 在 kind 集群里安装 Argo CD（拉取式 CD 的控制器）
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$env:PATH = "$Root\.bin;$env:PATH"

$manifest = Join-Path $Root '.bin\argocd-install.yaml'
if (-not (Test-Path $manifest)) {
    Write-Host '下载 Argo CD 安装清单（走 gh-proxy）...'
    curl.exe -sL --max-time 180 -o $manifest `
        'https://gh-proxy.com/https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml'
    if ((Get-Item $manifest).Length -lt 100kb) { throw '安装清单下载不完整，检查网络后重试' }
}

Write-Host '应用清单（镜像来自 quay.io / ghcr.io，首次约 2-3 分钟）...'
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n argocd -f $manifest

Write-Host '等待 Argo CD 就绪...'
foreach ($d in 'argocd-server', 'argocd-repo-server', 'argocd-applicationset-controller', 'argocd-redis') {
    kubectl -n argocd rollout status "deploy/$d" --timeout=300s
}

if (Test-Path (Join-Path $Root 'argocd\application.yaml')) {
    kubectl apply -f (Join-Path $Root 'argocd\application.yaml')
}

Write-Host ''
Write-Host '登录信息：' -ForegroundColor Green
$pwd = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' 2>$null
if ($pwd) { Write-Host ("  用户名 admin / 密码 " + [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($pwd))) }
Write-Host '  打开 UI：kubectl -n argocd port-forward svc/argocd-server 8081:443  然后访问 https://127.0.0.1:8081'