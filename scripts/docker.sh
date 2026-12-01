#!/usr/bin/env bash
# Docker Compose deployment controller for Academic Agent.

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

COMPOSE_BASE="$DEPLOY_DIR/docker/compose.yaml"
COMPOSE_DWS="$DEPLOY_DIR/docker/compose.dws.yaml"

usage() {
  cat <<'EOF'
用法: ./deploy.sh docker <命令> [选项]

命令:
  up [--build] [--no-dws]      启动完整容器栈（postgres + api + web）
  down [--volumes]             停止并移除容器（默认保留数据库卷，传入 --volumes 会清空数据！）
  restart                      重启所有容器
  build [--no-cache]           仅构建 api 与 web 镜像
  rebuild                      无数据丢失地重新构建并滚动重建容器
  logs [service]               查看容器日志（可选: postgres / api / web）
  status | ps                  查看容器状态与健康检查
  db-up                        仅启动 PostgreSQL 容器（便于本地模式复用数据库）
  db-down                      仅停止 PostgreSQL 容器
  config                       校验并输出渲染后的 Compose 配置（脱敏）
EOF
}

compose_files() {
  local no_dws="${1:-0}"
  COMPOSE_ARGS=(--env-file "$ENV_FILE" -f "$COMPOSE_BASE")
  if [[ "$no_dws" -ne 1 && -n "${DWS_HOST_BINARY:-}" ]]; then
    log_info "检测到 DWS_HOST_BINARY，已附加 DWS 容器覆盖配置 (compose.dws.yaml)"
    COMPOSE_ARGS+=(-f "$COMPOSE_DWS")
  fi
}

run_compose() {
  detect_compose
  "${COMPOSE_CMD[@]}" "${COMPOSE_ARGS[@]}" "$@"
}

CMD="${1:-help}"
shift || true

case "$CMD" in
  -h|--help|help)
    usage; exit 0 ;;

  up)
    BUILD_FLAG=()
    NO_DWS=0
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --build) BUILD_FLAG=(--build); shift ;;
        --no-dws) NO_DWS=1; shift ;;
        *) die "未知选项: $1" ;;
      esac
    done
    load_env
    check_repo_layout
    validate_env docker
    check_docker_daemon
    if [[ "$NO_DWS" -eq 1 ]]; then
      export DISABLE_DWS=true
    fi
    compose_files "$NO_DWS"
    log_info "启动 Docker 部署栈..."
    run_compose up -d "${BUILD_FLAG[@]}"
    wait_http_health "http://127.0.0.1:${WEB_PORT:-8080}/api/v1/health" "Web/API 统一入口" 90
    admin_note="${BOOTSTRAP_ADMIN_USERNAME:-admin}（密码见 deploy/.env 的 BOOTSTRAP_ADMIN_PASSWORD）"
    admin_rc=0
    "$DEPLOY_DIR/scripts/admin.sh" verify --mode docker --quiet || admin_rc=$?
    if [[ "$admin_rc" -eq 0 ]]; then
      admin_note="${BOOTSTRAP_ADMIN_USERNAME:-admin}（已初始化并验证可登录，密码见 deploy/.env）"
    elif [[ "$admin_rc" -eq 2 ]]; then
      admin_note="数据库已存在既有管理员（未覆盖，请使用原管理员账号登录）"
    fi
    log_ok "Docker 部署启动成功！"
    printf '\n  Study OS 前台 : http://localhost:%s/\n  管理控制台     : http://localhost:%s/admin\n  管理员账号     : %s\n  API 健康检查   : http://localhost:%s/api/v1/health\n  定时刷新状态   : REFRESH_PAUSED=%s\n\n' \
      "${WEB_PORT:-8080}" "${WEB_PORT:-8080}" "$admin_note" "${WEB_PORT:-8080}" "${REFRESH_PAUSED:-true}"
    ;;

  down)
    VOL_FLAG=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --volumes|-v) VOL_FLAG=(--volumes); shift ;;
        *) die "未知选项: $1" ;;
      esac
    done
    load_env
    check_docker_daemon
    compose_files 0
    if [[ ${#VOL_FLAG[@]} -gt 0 ]]; then
      log_warn "正在停止容器并清除 postgres_data 数据卷..."
    else
      log_info "正在停止容器（保留数据库卷）..."
    fi
    run_compose down "${VOL_FLAG[@]}"
    log_ok "容器已停止。"
    ;;

  restart)
    load_env
    check_docker_daemon
    compose_files 0
    run_compose restart
    wait_http_health "http://127.0.0.1:${WEB_PORT:-8080}/api/v1/health" "Web/API 统一入口" 60
    log_ok "容器已重启。"
    ;;

  build)
    BUILD_ARGS=()
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --no-cache) BUILD_ARGS+=(--no-cache); shift ;;
        *) die "未知选项: $1" ;;
      esac
    done
    load_env
    check_repo_layout
    check_docker_daemon
    compose_files 0
    log_info "构建 api 与 web 镜像..."
    run_compose build "${BUILD_ARGS[@]}"
    log_ok "镜像构建完成。"
    ;;

  rebuild)
    load_env
    check_repo_layout
    validate_env docker
    check_docker_daemon
    compose_files 0
    log_info "重新构建镜像并重建容器..."
    run_compose build
    run_compose up -d --force-recreate
    wait_http_health "http://127.0.0.1:${WEB_PORT:-8080}/api/v1/health" "Web/API 统一入口" 90
    log_ok "重建完成。"
    ;;

  logs)
    load_env
    check_docker_daemon
    compose_files 0
    run_compose logs -f --tail=100 "$@"
    ;;

  status|ps)
    load_env
    check_docker_daemon
    compose_files 0
    run_compose ps
    if curl -fsS --max-time 2 "http://127.0.0.1:${WEB_PORT:-8080}/api/v1/health" >/dev/null 2>&1; then
      log_ok "统一入口健康: http://127.0.0.1:${WEB_PORT:-8080}/api/v1/health"
    else
      log_warn "统一入口暂未响应: http://127.0.0.1:${WEB_PORT:-8080}/api/v1/health"
    fi
    ;;

  db-up)
    load_env
    check_docker_daemon
    compose_files 1
    log_info "仅启动 PostgreSQL 容器..."
    run_compose up -d postgres
    log_ok "PostgreSQL 容器已启动（监听 127.0.0.1:${POSTGRES_PORT:-5432}）。"
    ;;

  db-down)
    load_env
    check_docker_daemon
    compose_files 1
    run_compose stop postgres
    log_ok "PostgreSQL 容器已停止。"
    ;;

  config)
    load_env
    check_repo_layout
    compose_files 0
    detect_compose
    "${COMPOSE_CMD[@]}" "${COMPOSE_ARGS[@]}" config --no-interpolate
    ;;

  *)
    die "未知 docker 子命令: $CMD（使用 ./deploy.sh docker --help 查看用法）" ;;
esac
