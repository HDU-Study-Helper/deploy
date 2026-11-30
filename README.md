# Academic Agent Deploy

面向 **Academic Agent（HDU-Study-Helper）** 的独立脚本化部署仓库，支持 **Docker 全栈容器部署** 与 **宿主机本地部署** 两种模式，覆盖完整前后端构建与运行链路：

- **管理控制台（`/admin`）**：`client/admin-client`（React 19 + shadcn/ui）编译并嵌入 Go 后端
- **后端 API 与多智能体运行时（`/api/v1/*`）**：`agent/framework` + `backend`（Go 1.24 + PostgreSQL 17）
- **Study OS 学生工作台（`/`）**：`client/web-client`（React 19 + Vite 6）
- **可选钉钉 DWS CLI**：自动按 `.env` 中 `DWS_HOST_BINARY` / `DWS_BINARY` 启用或跳过

默认配置遵循安全基线：**`API_ONLY=false`**（支持新用户引导后自动拉取与首轮整理），**`REFRESH_PAUSED=true`**（启动时全局定时刷新保持暂停，可在 `/admin/tasks` 随时开启）。

---

## 目录结构

```text
deploy/
├── deploy.sh                   # 统一入口命令
├── .env.example                # 配置模板（真实 .env 由 init 生成且已忽略）
├── docker/
│   ├── compose.yaml            # 全栈 Compose（postgres + api + web）
│   ├── compose.dws.yaml        # 可选：挂载宿主机 DWS CLI 覆盖配置
│   ├── Dockerfile.api          # 多阶段构建：admin-client -> Go api -> Debian 运行时
│   ├── Dockerfile.web          # 多阶段构建：web-client -> Nginx 1.27 托管与反代
│   └── nginx.conf.template     # SPA 路由、/api 与 /admin 反代、SSE 无缓冲长超时
└── scripts/
    ├── common.sh               # 公共日志、环境变量校验、健康检查与密钥工具
    ├── init.sh                 # 生成 600 权限 deploy/.env（支持复用 backend/.env）
    ├── doctor.sh               # 部署前环境自检
    ├── docker.sh               # Docker 模式编排脚本
    └── local.sh                # 本地模式编译、进程托管与日志脚本
```

> 默认假定 `deploy/` 与 `agent/`、`backend/`、`client/` 位于同一父目录下；如路径不同，可在 `deploy/.env` 中修改 `PROJECT_ROOT`。

---

## 方式一：Docker 容器部署（推荐用于服务器 / 干净环境）

Nginx 对外提供单源统一入口（默认 `http://localhost:8080`），`/` 托管 Study OS 静态构建，`/api/` 与 `/admin` 透明反代至 `api` 容器（含 SSE 实时轨迹无缓冲配置）。

```bash
cd deploy

# 1. 生成配置文件（自动生成 32B CREDENTIAL_KEY、数据库密码与管理员密码，权限 600）
./deploy.sh init --mode docker

# 2. 环境自检
./deploy.sh doctor docker

# 3. 构建并启动完整栈（postgres + api + web）
./deploy.sh docker up --build

# 常用运维命令
./deploy.sh docker status          # 查看容器状态与健康检查
./deploy.sh docker logs api        # 查看后端日志
./deploy.sh docker rebuild         # 代码更新后重新构建（保留 postgres_data 数据卷）
./deploy.sh docker down            # 停止并清理容器（保留数据卷；加 --volumes 才清空数据）
```

### 启用可选钉钉 DWS（Docker 模式）

在 `deploy/.env` 中设置：

```dotenv
DWS_HOST_BINARY=/usr/local/bin/dws
DWS_BINARY_SHA256=<dws 二进制的 sha256>
```

运行 `./deploy.sh docker up` 时会自动加载 `docker/compose.dws.yaml` 将宿主机二进制以只读方式挂载进 `api` 容器的 `/usr/local/bin/dws`。

---

## 方式二：本地脚本化部署（宿主机直接编译运行）

适合本机开发、联调或无 Docker 守护进程环境，统一托管后端 API 与 Study OS 前端进程（PID 与日志位于 `deploy/.run/`）。

```bash
cd deploy

# 1. 生成配置（如已有 ../backend/.env 且想复用现有数据库/凭据，可加 --sync-backend-env）
./deploy.sh init --mode local --sync-backend-env

# 2. 环境自检
./deploy.sh doctor local

# 3. 编译并启动（默认 --prod 生产包预览模式；开发联调可换用 --dev）
./deploy.sh local up --prod
# 若宿主机未原生安装 PostgreSQL，可加 --with-docker-db 自动拉起数据库容器：
# ./deploy.sh local up --prod --with-docker-db

# 常用运维命令
./deploy.sh local build            # 仅重新编译 admin-client + backend/bin/api + web-client/dist
./deploy.sh local status           # 查看托管 PID 与健康状态
./deploy.sh local logs all         # 同时查看前后端实时日志（可选 api / web / all）
./deploy.sh local restart          # 快速重启（不重新编译）
./deploy.sh local down             # 优雅停止托管的前后端进程
```

---

## 快捷统一入口

也可以直接通过 `up / down / restart` 搭配 `--mode`（或在交互式终端中按提示选择）：

```bash
./deploy.sh up --mode docker --build
./deploy.sh up --mode local --prod
./deploy.sh status
./deploy.sh down --mode local
```

## 安全注意事项

1. `deploy/.env` 已列入 `.gitignore`，且 `init` 默认以 `600` 权限写入，切勿提交到任何 Git 仓库。
2. 线上配置 HTTPS 域名时，请将 `PUBLIC_ORIGIN` 改为完整 `https://your-domain` 并设置 `COOKIE_SECURE=true`。
3. 如在国内网络构建 Docker 镜像较慢，可在 `deploy/.env` 中取消注释 `GOPROXY` 与 `NPM_REGISTRY`。
