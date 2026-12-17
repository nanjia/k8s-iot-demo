# K8s 本地练手项目：设备测温数据上报服务

在一台 Windows + Podman 的机器上，用 **kind**（Kubernetes in Docker，容器里跑 K8s）搭单机集群，
跑一个「设备上报 → PostgreSQL 落库 → 查询/聚合」的最小可用服务。

这套东西的真实用途不是生产，而是：**把 K8s 的常用对象都摸一遍，且工作流和线上一致**（镜像 → 部署 → 探针 → 滚动更新 → 自愈）。

---

## 一、这台机器适合用 K8s 做什么

| 能做的 | 说明 |
| --- | --- |
| 本地开发/联调环境 | 应用、数据库、中间件整套跑起来，和线上 manifest 基本一致 |
| 学习与面试准备 | Deployment / StatefulSet / Service / ConfigMap / Secret / Job / CronJob / 探针 / 资源限制，一套全覆盖 |
| CI 里的集成测试 | 提交代码后拉起集群跑端到端测试，跑完销毁 |
| 验证部署方案 | 上线前先验证滚动更新、启动探针参数、资源 requests 是否合理 |
| 边缘/单机小规模部署 | 换 k3s 就是同一套 manifest，可以真上线（工地、机房单机场景） |

| 不适合的 | 原因 |
| --- | --- |
| 当生产高可用集群 | kind 单节点，控制面和业务抢同一个内核，节点挂了全挂 |
| 压测性能 / 评估吞吐 | 容器套在 Podman 虚拟机里，CPU 和 IO 都有额外开销 |
| 学集群运维（etcd 备份、节点扩缩容、升级） | 单节点体现不出来，需要多节点或云上集群 |

> 一句话：**拿它练「怎么把一个服务正确地跑在 K8s 上」，不要拿它练「怎么运维一个集群」。**

---

## 二、架构

```
Windows 主机
└─ Podman 虚拟机（6C/6G, WSL2）
   └─ kind 节点容器 demo-control-plane（K8s v1.37, containerd）
      └─ 命名空间 iot-demo
         ├─ StatefulSet postgres-0  ── headless Service postgres:5432 ── PVC 1Gi（local-path）
         ├─ Deployment telemetry-api (2 副本) ── Service telemetry-api:80 → 8000
         ├─ Job   telemetry-migrate   一次性建表
         └─ CronJob telemetry-cleanup 每 10 分钟清理 7 天前数据
```

访问链路：`http://127.0.0.1:8080` --port-forward--> `svc/telemetry-api:80` --> 后端 Pod:8000 --> `postgres:5432`

## 三、目录

```
G:\k8s
├─ app\                     业务代码（FastAPI）
│  ├─ main.py               接口：/healthz /readyz /api/v1/points /api/v1/stats /
│  ├─ requirements.txt
│  └─ Dockerfile            非 root(uid 10001) + 清华 pip 源
├─ k8s\
│  ├─ base\                 全部清单 + kustomization.yaml
│  │  ├─ 00-namespace.yaml
│  │  ├─ 01-config.yaml     ConfigMap（普通配置）+ Secret（密码）
│  │  ├─ 02-postgres.yaml   headless Service + StatefulSet + volumeClaimTemplates
│  │  ├─ 03-migrate-job.yaml 建表 SQL 放 ConfigMap，由 Job 执行
│  │  ├─ 04-api.yaml        Deployment（探针/资源/安全上下文）+ ClusterIP Service
│  │  └─ 05-cronjob.yaml    定时清理
│  └─ overlays\
│     ├─ local\             本地层：用 kind 节点里的本地镜像
│     └─ prod\              生产层：镜像指向 GHCR，tag 由 CI 回写
├─ argocd\
│  ├─ install.ps1           安装 Argo CD 并注册 Application
│  └─ application.yaml      Argo 的 Application（盯 k8s/overlays/prod）
├─ .github\workflows\ci.yaml 测试 → 构建推 GHCR → 回写 tag
├─ tests\test_api.py        接口冒烟测试（不连库）
├─ scripts\
│  ├─ setup.ps1             从零建集群 + 构建 + 部署
│  ├─ deploy.ps1            改代码后：重建镜像 → 滚动更新（不走 CI 时用）
│  └─ destroy.ps1           删除集群
└─ .bin\                    kubectl.exe / kind.exe（免安装，不进 PATH 也行）
```

## 四、快速开始

首次搭建（集群还没建时）：

```powershell
cd G:\k8s
.\scripts\setup.ps1
```

日常使用：

```powershell
$env:PATH = "G:\k8s\.bin;$env:PATH"     # 让 kubectl/kind 可用
kubectl -n iot-demo port-forward svc/telemetry-api 8080:80
```

浏览器打开 <http://127.0.0.1:8080/>，或压数据：

```powershell
$body = @{ device_id='ZJ-51-13-272'; metric='beiweng'; value=58.6 } | ConvertTo-Json
Invoke-RestMethod http://127.0.0.1:8080/api/v1/points -Method Post -Body $body -ContentType 'application/json'
Invoke-RestMethod http://127.0.0.1:8080/api/v1/stats
```

> 电脑重启后集群不会自动恢复：`podman machine start` → `kind create cluster --name demo` 已有集群会在 Podman 起来后仍存在（kind 节点容器仍在），直接 `kubectl get nodes` 验证即可。

## 五、常用命令

```powershell
kubectl -n iot-demo get all                       # 一览
kubectl -n iot-demo get pods -o wide
kubectl -n iot-demo logs -f deploy/telemetry-api  # 看日志
kubectl -n iot-demo describe pod <pod>            # 排查：探针/调度/事件都在这里
kubectl -n iot-demo exec -it postgres-0 -- psql -U telemetry -d telemetry -c '\dt'
kubectl -n iot-demo scale deploy/telemetry-api --replicas=4
kubectl -n iot-demo delete pod <pod>              # 删一个看自愈（约 10 秒内补齐）
kubectl -n iot-demo rollout undo deploy/telemetry-api   # 回滚上一版
kubectl -n iot-demo get pvc,configmap,secret,cronjob
```

## 六、两个已经踩过的坑（重要）

**1）节点拉不到 docker.io 镜像**
直接 `connect: connection refused`（registry-1.docker.io 被墙）。两种解法，脚本里两种都用了：

- 给节点 containerd 配镜像加速（已写进 `setup.ps1`）：

  ```toml
  [plugins."io.containerd.grpc.v1.cri".registry.mirrors."docker.io"]
    endpoint = ["https://docker.m.daocloud.io", "https://registry-1.docker.io"]
  ```

  改完 `systemctl restart containerd`，配置文件在节点内 `/etc/containerd/config.toml`。

- 或者用 Podman 从镜像站拉下来，再灌进节点：`podman save` → `podman cp` → `ctr -n k8s.io images import`。
  脚本 `setup.ps1` 里的 `Import-ImageToNode` 就是这个逻辑（kind 的 `kind load docker-image` 在 Podman 后端下会报 "not present locally"，走 tar 更稳）。

**2）`envFrom` 把应用的配置污染到数据库容器**
最开始 Postgres 也 `envFrom: telemetry-config`，结果 `PGHOST=postgres` 被 `pg_isready` 继承，探针去做 DNS 解析 + 1 秒超时就超时 → 容器被反复杀掉重启。

教训：
- 不同角色的容器只取自己需要的变量，数据库别继承应用 ConfigMap；
- 探针默认走本地 `127.0.0.1`，别走 Service 名；
- liveness 的 `initialDelaySeconds` 和 `timeoutSeconds` 要给够，否则会「启动 → 被杀 → 再启动」死循环。

## 七、接下来可以练什么

| 练习 | 做法 |
| --- | --- |
| 自动扩缩容 | 装 metrics-server（注意 `--kubelet-insecure-tls`），加 HPA 按 CPU 70% 扩到 5 副本 |
| 外部访问 | `kind create cluster` 时加 `extraPortMappings`（hostPort 80→containerPort 30080），配 Ingress + NodePort |
| 多环境 | 用 Kustomize：`k8s/base` + `k8s/overlays/dev`、`prod`，改副本数和镜像 tag |
| 灰度发布 | 把 Deployment 拆成 `api-stable` / `api-canary`，Service 按权重切流量 |
| 多节点 | `kind create cluster --config` 里写 1 control-plane + 2 workers，练 `nodeSelector`/`affinity`/`taints` |
| 配置热更新 | 挂 ConfigMap 为 subPath 之外的方式（volume），改 ConfigMap 后 Pod 内文件自动更新 |
| 可观测性 | 加 `/metrics`（prometheus_client）+ Prometheus/Grafana，或只用 `kubectl top` |

---

## 八、CI/CD 流水线（GitHub Actions → GHCR → Argo CD）

### 设计要点

推式部署在这里行不通：GitHub 的托管 Runner 没有你家里的网络入口，进不了 kind 集群。
所以用**拉取式**：CI 只负责出镜像 + 改 Git，集群里的 Argo CD 自己把 Git 状态拉下来对齐。

```
 git push main
      │
      ▼
 GitHub Actions
  ①test   装依赖 / compileall / pytest
  ②build  docker buildx → ghcr.io/nanjia/k8s-iot-demo:<commit-sha>
  ③deploy sed 改 k8s/overlays/prod/kustomization.yaml 的 newTag → commit 回 main
      │
      ▼（Argo CD 每 3 分钟轮询 Git）
 Argo CD (集群内)
  git clone → kustomize build k8s/overlays/prod → diff → apply → 滚动更新
```

三个关键原则：

1. **镜像 tag 用 commit sha，不用 latest** —— 可回滚、可追溯。
2. **CD 阶段不碰集群** —— `deploy` job 只改 Git 里的一行 tag，谁有集群权限谁才 apply。
3. **集群状态以 Git 为准** —— `selfHeal: true`，有人手工 `kubectl edit` 会被拉回。

### 触发与观察

```powershell
# 改完代码推上去，流水线自动跑
git add -A; git commit -m "feat: xxx"; git push

# 看流水线
# https://github.com/nanjia/k8s-iot-demo/actions

# 看 Argo 同步状态
kubectl -n argocd get applications
kubectl -n argocd get app iot-demo -o jsonpath='{.status.sync.status} {.status.health.status}'

# 打开 Argo UI
kubectl -n argocd port-forward svc/argocd-server 8081:443   # https://127.0.0.1:8081
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | %{[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_))}
```

### 国内网络下的三个必要处理

| 问题 | 处理 |
| --- | --- |
| `github.com` 的 git 协议被阻断 | Argo 的 repoURL 用 `https://gh-proxy.com/https://github.com/...git` 中转（只读拉取，公开仓库无需凭据） |
| GHCR 可以访问，但要匿名拉公开镜像 | 仓库设为公开，包可见性默认跟随仓库；私有仓库需给节点配 `imagePullSecret` |
| 节点直连 `ghcr.io` 拉镜像极慢（几十分钟拉不完） | 给节点 containerd 加 `ghcr.io → ghcr.nju.edu.cn` 镜像源（已写进 `setup.ps1`） |
| Argo 的 redis 镜像在 `public.ecr.aws`，拉不动 | 换成 `docker.io/library/redis:8.10.1-alpine`，并用 Podman 预导入节点 |
| Argo 清单里 `imagePullPolicy: Always`，重启就重拉 228MB | 改成 `IfNotPresent`，镜像走节点缓存 |
| CI 机器人回写 tag 后，本地 `git push` 被拒 | `git pull --rebase` 后再推（本地落后一个 `chore: deploy` 提交） |

### 回滚

```powershell
# 方式一：Argo 里点 History → 回滚到上一个 revision（本质是 Git revert）
kubectl -n argocd patch app iot-demo --type merge -p '{"spec":{"source":{"targetRevision":"<old-sha>"}}}'

# 方式二：直接 git revert 那个 chore: deploy 提交，Argo 自动跟上（推荐）
git revert <sha>; git push
```