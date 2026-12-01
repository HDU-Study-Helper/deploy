#!/usr/bin/env bash
# Unified deployment CLI for Academic Agent (supports Docker and Local modes).

set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DEPLOY_DIR/scripts/common.sh"

usage() {
  cat <<'EOF'
Academic Agent 统一部署脚本 (Docker / 本地双模式)

用法:
  ./deploy.sh submodule <init|update|status>
                                      初始化、同步更新或查看 4 个源码子模块状态
  ./deploy.sh init   [--mode docker|local] [--admin-user <u>] [--admin-password <p>] [--prompt-admin] [--sync-backend-env] [--force]
                                      生成安全配置文件 deploy/.env（权限 600）
  ./deploy.sh admin  <init|verify|create> [选项]
                                      初始化/校验初始管理员账号或新增管理员
  ./deploy.sh dws    <install|status> [选项]
                                      下载校验固定版本官方钉钉 DWS CLI (v1.0.65)
  ./deploy.sh doctor [all|docker|local]
                                      执行部署前环境与配置自检

  ./deploy.sh docker <子命令> [选项]  Docker 容器化全栈部署（postgres + api + web）
      常用: up --build | down | rebuild | restart | status | logs [svc] | db-up | config

  ./deploy.sh local  <子命令> [选项]  宿主机本地脚本化部署（admin-client + Go API + Study OS）
      常用: build | up [--prod|--dev] [--no-build] [--with-docker-db] | down | restart | status | logs

  ./deploy.sh up   [--mode docker|local] [透传参数...]
                                      快捷一键启动（未指定 --mode 且在终端下会交互选择）
  ./deploy.sh down [--mode docker|local] [透传参数...]
                                      快捷一键停止
  ./deploy.sh status                  同时查看本地托管状态与 Docker 容器状态
  ./deploy.sh help                    显示此帮助

示例:
  # 1) Docker 一键部署
  ./deploy.sh init --mode docker
  ./deploy.sh docker up --build

  # 2) 本地一键部署（复用 ../backend/.env 中的现有数据库与凭据）
  ./deploy.sh init --mode local --sync-backend-env
  ./deploy.sh local up --prod
EOF
}

pick_mode_interactive() {
  if [[ ! -t 0 ]]; then
    die "非交互式终端请显式指定 --mode docker 或 --mode local"
  fi
  printf '请选择部署方式:\n  1) Docker 容器部署 (postgres + api + nginx web)\n  2) 本地部署 (宿主机编译并运行前后端)\n请输入编号 [1/2]: '
  local choice
  read -r choice
  case "$choice" in
    1|docker) echo "docker" ;;
    2|local)  echo "local" ;;
    *) die "无效选择: $choice" ;;
  esac
}

CMD="${1:-help}"
shift || true

case "$CMD" in
  -h|--help|help)
    usage ;;
  submodule)
    SUB_CMD="${1:-status}"
    case "$SUB_CMD" in
      init)
        log_info "初始化全部源码子模块 (agent / backend / web-client / admin-client)..."
        git -C "$DEPLOY_DIR" submodule update --init --recursive
        log_ok "子模块初始化完成。"
        ;;
      update)
        log_info "拉取全部子模块远端最新 main 分支..."
        git -C "$DEPLOY_DIR" submodule update --init --remote --merge
        log_ok "子模块已更新。如需锁定新版本指针，请检查 git status 后提交 deploy 仓库。"
        git -C "$DEPLOY_DIR" submodule status
        ;;
      status)
        git -C "$DEPLOY_DIR" submodule status
        ;;
      *)
        die "用法: ./deploy.sh submodule <init|update|status>" ;;
    esac
    ;;
  init)
    exec "$DEPLOY_DIR/scripts/init.sh" "$@" ;;
  admin)
    exec "$DEPLOY_DIR/scripts/admin.sh" "$@" ;;
  dws)
    exec "$DEPLOY_DIR/scripts/dws.sh" "$@" ;;
  doctor)
    exec "$DEPLOY_DIR/scripts/doctor.sh" "$@" ;;
  docker)
    exec "$DEPLOY_DIR/scripts/docker.sh" "$@" ;;
  local)
    exec "$DEPLOY_DIR/scripts/local.sh" "$@" ;;
  up|down|restart)
    MODE=""
    PASSTHROUGH=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --mode) MODE="${2:-}"; shift 2 ;;
        --mode=*) MODE="${1#*=}"; shift ;;
        *) PASSTHROUGH+=("$1"); shift ;;
      esac
    done
    if [[ -z "$MODE" ]]; then
      MODE="$(pick_mode_interactive)"
    fi
    case "$MODE" in
      docker) exec "$DEPLOY_DIR/scripts/docker.sh" "$CMD" "${PASSTHROUGH[@]}" ;;
      local)  exec "$DEPLOY_DIR/scripts/local.sh" "$CMD" "${PASSTHROUGH[@]}" ;;
      *) die "不支持的 --mode: $MODE（仅支持 docker 或 local）" ;;
    esac
    ;;
  status)
    log_info "=== 本地部署状态 ==="
    "$DEPLOY_DIR/scripts/local.sh" status || true
    log_info "=== Docker 部署状态 ==="
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1 && [[ -f "$ENV_FILE" ]]; then
      "$DEPLOY_DIR/scripts/docker.sh" status || true
    else
      log_info "Docker Daemon 未连接或尚未初始化 $ENV_FILE，跳过 Docker 状态查询"
    fi
    ;;
  *)
    die "未知命令: $CMD（运行 ./deploy.sh help 查看全部命令）" ;;
esac
