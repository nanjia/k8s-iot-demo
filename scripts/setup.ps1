# 从零搭建 demo 集群：kind(容器内 K8s) + Podman 后端
# 前提：Podman 已安装，且 G:\k8s\.bin 下有 kubectl.exe / kind.exe
param(
    [string] $ClusterName = 'demo',
    [string] $Namespace   = 'iot-demo'
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$env:PATH = "$Root\.bin;$env:PATH"
$env:KIND_EXPERIMENTAL_PROVIDER = 'podman'

function Import-ImageToNode {
    param([string] $SourceImage, [string] $TargetImage, [string] $Node)
    $tar = Join-Path $env:TEMP 'k8s-import.tar'
    Write-Host "  [pull] $SourceImage"
    podman pull $SourceImage | Out-Null
    if (podman images --format '{{.Repository}}:{{.Tag}}' | Where-Object { $_ -eq $TargetImage }) {
        # 已存在同标签镜像则跳过打标签
    } else {
        podman tag $SourceImage $TargetImage
    }
    Write-Host "  [save] $TargetImage"
    podman save -o $tar $TargetImage | Out-Null
    podman cp $tar "${Node}:/tmp/import.tar"
    podman exec $Node ctr -n k8s.io images import /tmp/import.tar | Out-Null
    podman exec $Node rm -f /tmp/import.tar
    Remove-Item $tar -Force -ErrorAction SilentlyContinue
    Write-Host "  [ok] 已导入节点 $Node"
}

# 1. 确保 Podman 虚拟机在跑
$state = (podman machine inspect --format '{{.State}}' 2>$null)
if ($state -ne 'running') {
    Write-Host '启动 Podman 虚拟机...'
    podman machine start
}

# 2. 创建集群
$existing = kind get clusters 2>$null
if ($existing -contains $ClusterName) {
    Write-Host "集群 $ClusterName 已存在，跳过创建"
} else {
    kind create cluster --name $ClusterName --wait 120s
}

$node = "$ClusterName-control-plane"

# 3. 给节点 containerd 配国内镜像（registry-1.docker.io 直连会被拒）
Write-Host '配置节点 containerd 镜像加速...'
$snippet = @'


[plugins."io.containerd.grpc.v1.cri".registry.mirrors."docker.io"]
  endpoint = ["https://docker.m.daocloud.io", "https://registry-1.docker.io"]

[plugins."io.containerd.grpc.v1.cri".registry.mirrors."ghcr.io"]
  endpoint = ["https://ghcr.nju.edu.cn", "https://ghcr.io"]
'@
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($snippet))
podman exec $node sh -c "grep -q daocloud /etc/containerd/config.toml || echo $b64 | base64 -d >> /etc/containerd/config.toml"
podman exec $node sh -c "systemctl restart containerd"
Start-Sleep -Seconds 5

# 4. 预置基础镜像（走镜像站，绕开节点直连 docker.io 的问题）
Write-Host '预置 postgres 镜像...'
Import-ImageToNode -SourceImage 'docker.m.daocloud.io/library/postgres:16-alpine' `
                   -TargetImage 'docker.io/library/postgres:16-alpine' `
                   -Node $node

# 5. 构建并导入业务镜像
Write-Host '构建业务镜像...'
podman build -t telemetry-api:0.1.0 (Join-Path $Root 'app')
$tar = Join-Path $env:TEMP 'telemetry-api.tar'
podman save -o $tar 'localhost/telemetry-api:0.1.0' | Out-Null
podman cp $tar "${node}:/tmp/app.tar"
podman exec $node ctr -n k8s.io images import /tmp/app.tar | Out-Null
podman exec $node rm -f /tmp/app.tar
Remove-Item $tar -Force -ErrorAction SilentlyContinue

# 6. 部署（本地层：用节点里的本地镜像）
kubectl apply -k (Join-Path $Root 'k8s\overlays\local')
kubectl -n $Namespace rollout status statefulset/postgres --timeout=180s
kubectl -n $Namespace wait --for=condition=complete job/telemetry-migrate --timeout=180s
kubectl -n $Namespace rollout status deployment/telemetry-api --timeout=180s

Write-Host ''
Write-Host '部署完成。访问方式：' -ForegroundColor Green
Write-Host "  kubectl -n $Namespace port-forward svc/telemetry-api 8080:80"
Write-Host '  浏览器打开 http://127.0.0.1:8080/'