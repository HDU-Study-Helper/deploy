# Academic Agent Deploy

面向 **Academic Agent（HDU-Study-Helper）** 的一体化脚本化部署仓库，通过 **Git Submodule** 集成全部 4 个核心源码仓库，开箱支持 **Docker 全栈容器部署** 与 **宿主机本地部署** 两种模式：

- `agent/` — [HDU-Study-Helper/agent](https://github.com/HDU-Study-Helper/agent)（Go 多智能体框架）
- `backend/` — [HDU-Study-Helper/backend](https://github.com/HDU-Study-Helper/backend)（Go 1.24 模块化后端 API + 嵌入 `/admin`）
- `client/web-client/` — [HDU-Study-Helper/web-client](https://github.com/HDU-Study-Helper/web-client)（Study OS 学生工作台）
- `client/admin-client/` — [HDU-Study-Helper/admin-client](https://github.com/HDU-Study-Helper/admin-client)（shadcn/ui 独立管理控制台）

默认配置遵循安全基线：**`API_ONLY=false`**（支持新用户引导后自动拉取与首轮整理），**`REFRESH_PAUSED=true`**（启动时全局定时刷新保持暂停，可在 `/admin/tasks` 随时开启）。

---

## 全新服务器一键拉取

子模块在 `.gitmodules` 中使用**相对路径**，克隆 `deploy` 时自动继承你选择的 HTTPS 或 SSH 协议：

```bash
# 方式 A：HTTPS（无需配置 SSH Key，推荐服务器使用）
git clone --recursive https://github.com/HDU-Study-Helper/deploy.git
cd deploy

# 方式 B：SSH（开发机推荐）
git clone --recursive git@github.com:HDU-Study-Helper/deploy.git
cd deploy

# 如果忘记加 --recursive，补跑一次即可：
./deploy.sh submodule init
```

后续同步各子模块最新代码：

```bash
./deploy.sh submodule status    # 查看当前锁定的 4 个子模块 commit
./deploy.sh submodule update    # 拉取 4 个子模块各自 main 分支最新提交
```

---

## 目录结构

```text
deploy/
├── .gitmodules                 # 4 个源码子模块定义（相对 URL，跟踪 main）
├── agent/                      # [submodule] 智能体框架
├── backend/                    # [submodule] Go 后端
├── client/
│   ├── web-client/             # [submodule] Study OS 前端
│   └── admin-client/           # [submodule] 管理台前端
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
    ├── init.sh                 # 生成 600 权限 deploy/.env（支持自定义管理员与复用 backend/.env）
    ├── admin.sh                # 初始管理员建账检查、登录校验与额外管理员创建
    ├── dws.sh                  # 下载并严格校验固定版本官方钉钉 DWS CLI (v1.0.65)
    ├── doctor.sh               # 部署前环境自检
    ├── docker.sh               # Docker 模式编排脚本
    └── local.sh                # 本地模式编译、进程托管与日志脚本
```

---

## 方式一：Docker 容器部署（推荐用于服务器 / 干净环境）

Nginx 对外提供单源统一入口（默认 `http://localhost:8080`），`/` 托管 Study OS 静态构建，`/api/` 与 `/admin` 透明反代至 `api` 容器（含 SSE 实时轨迹无缓冲配置）。

```bash
# 1. 生成配置文件（自动生成 32B CREDENTIAL_KEY、数据库密码与管理员密码，权限 600）
./deploy.sh init --mode docker

# 2. 环境自检
./deploy.sh doctor docker

# 3. 构建并启动完整栈（postgres + api + web）
./deploy.sh docker up --build

# 常用运维命令
./deploy.sh docker status          # 查看容器状态与健康检查
./deploy.sh docker logs api        # 查看后端日志
./deploy.sh docker rebuild         # 子模块更新后重新构建（保留 postgres_data 数据卷）
./deploy.sh docker down            # 停止并清理容器（保留数据卷；加 --volumes 才清空数据）
```

### 钉钉官方 DWS CLI 自动下载与校验

- **Docker 模式**：`Dockerfile.api` 默认内置固定版本 **`dws v1.0.65`**（`INSTALL_DWS=true`），构建时自动按架构（`amd64` / `arm64`）从 GitHub Releases 下载并回退官方 npm 镜像（`registry.npmmirror.com` / `registry.npmjs.org`），严格校验压缩包与二进制双 SHA-256，容器启动即自动启用，**无需手动下载或挂载**。如需禁用可传 `--no-dws` 或设置 `DISABLE_DWS=true`。
- **本地模式**：执行 `./deploy.sh local up` 时，如 `deploy/.env` 未配置 `DWS_BINARY`，脚本会**自动调用 `./deploy.sh dws install`** 下载校验 `dws v1.0.65` 到 `deploy/.run/dws/v1.0.65/dws` 并写入 `.env`；也可单独运行：
  ```bash
  ./deploy.sh dws install    # 手动预先下载并校验 dws v1.0.65
  ./deploy.sh dws status     # 检查二进制路径与 SHA-256 校验状态
  ```
- 如需覆盖为宿主机已有二进制，在 `deploy/.env` 中配置 `DWS_HOST_BINARY` 与 `DWS_BINARY_SHA256` 即可。

---

## 方式二：本地脚本化部署（宿主机直接编译运行）

适合本机开发、联调或无 Docker 守护进程环境，统一托管后端 API 与 Study OS 前端进程（PID 与日志位于 `deploy/.run/`）。

```bash
# 1. 生成配置（如已有现成 backend/.env，可加 --sync-backend-env 复用数据库与凭据）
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

## 管理员账号初始化

后端首次启动时会自动执行数据库迁移，并在数据库**尚无任何 `role='admin'` 账号**时，依据 `deploy/.env` 中的 `BOOTSTRAP_ADMIN_USERNAME` 和 `BOOTSTRAP_ADMIN_PASSWORD` 原子创建初始管理员及全部 5 个默认智能体（若库中已有管理员，则不会覆盖已有密码）。

- **密码策略**：用户名 3–32 位（字母/数字开头，可含 `_ . -`），密码 12–72 位（另兼容本地演示组合 `admin / admin123`）。
- **配置方式**：
  ```bash
  # 方式 1：init 时自动生成强随机密码（写入 600 权限的 deploy/.env）
  ./deploy.sh init --mode docker

  # 方式 2：交互式指定初始管理员账号与密码（密码隐藏输入）
  ./deploy.sh init --mode docker --prompt-admin

  # 方式 3：非交互参数指定
  ./deploy.sh init --mode docker --admin-user rootadmin --admin-password 'YourStrongPassword123!'
  ```
- **初始化与校验命令**（`docker up` / `local up` 启动完成后也会自动校验一次）：
  ```bash
  ./deploy.sh admin init   --mode docker    # 校验配置并在必要时拉起后端完成初始管理员建账
  ./deploy.sh admin verify --mode docker    # 校验 deploy/.env 中的管理员凭证能否正常登录并自动登出
  ./deploy.sh admin create --username opsadmin --display-name '运维管理员'  # 额外创建一名管理员
  ```

---

## 快捷统一入口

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
