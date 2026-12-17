# 改完代码后：重新构建镜像 -> 导入节点 -> 滚动更新
param(
    [string] $Tag     = '0.1.0',
    [string] $Cluster = 'demo',
    [string] $Namespace = 'iot-demo'
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$env:PATH = "$Root\.bin;$env:PATH"

Write-Host "构建 telemetry-api:$Tag ..."
podman build -t "telemetry-api:$Tag" (Join-Path $Root 'app')

$node = "$Cluster-control-plane"
$tar  = Join-Path $env:TEMP 'telemetry-api.tar'
podman save -o $tar "localhost/telemetry-api:$Tag" | Out-Null
podman cp $tar "${node}:/tmp/app.tar"
podman exec $node ctr -n k8s.io images import /tmp/app.tar | Out-Null
podman exec $node rm -f /tmp/app.tar
Remove-Item $tar -Force -ErrorAction SilentlyContinue

kubectl -n $Namespace set image deployment/telemetry-api "api=localhost/telemetry-api:$Tag"
kubectl -n $Namespace rollout status deployment/telemetry-api --timeout=180s
kubectl -n $Namespace get pods -l app=telemetry-api