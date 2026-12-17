# 销毁 demo 集群（会删掉集群内所有数据，镜像仍保留在 Podman 里）
param(
    [string] $Cluster = 'demo',
    [switch] $WithImages
)
$Root = Split-Path -Parent $PSScriptRoot
$env:PATH = "$Root\.bin;$env:PATH"
$env:KIND_EXPERIMENTAL_PROVIDER = 'podman'

kind delete cluster --name $Cluster

if ($WithImages) {
    podman rmi -f localhost/telemetry-api:0.1.0 docker.io/library/postgres:16-alpine 2>$null | Out-Null
    Write-Host '已清理本地镜像'
}