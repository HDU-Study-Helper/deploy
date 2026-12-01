#!/usr/bin/env bash
# Native local deployment controller (builds & manages Go API + Admin UI + Study OS Web).

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

API_PID_FILE="$RUN_DIR/api.pid"
WEB_PID_FILE="$RUN_DIR/web.pid"
API_LOG="$LOG_DIR/api.log"
WEB_LOG="$LOG_DIR/web.log"

usage() {
  cat <<'EOF'
用法: ./deploy.sh local <命令> [选项]

命令:
  build [--skip-admin] [--skip-api] [--skip-web]
                          编译管理台(admin-client)、后端二进制(backend/bin/api)与前端产物(web-client/dist)
  up [--prod|--dev] [--no-build] [--no-dws] [--with-docker-db]
                          在后台启动本地前后端服务（默认自动下载校验 dws v1.0.65，--prod 生产预览 / --dev 热更新）
  down | stop             优雅停止本地托管的前后端进程
  restart [--prod|--dev]  重启本地托管的前后端进程（不重新编译）
  status                  查看进程 PID、端口和健康状态
  logs [api|web|all]      实时查看服务日志（默认 all）
EOF
}

build_all() {
  local skip_admin=0 skip_api=0 skip_web=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --skip-admin) skip_admin=1; shift ;;
      --skip-api)   skip_api=1; shift ;;
      --skip-web)   skip_web=1; shift ;;
      *) die "未知 build 选项: $1" ;;
    esac
  done

  check_repo_layout
  if [[ "$skip_admin" -eq 0 ]]; then
    command -v pnpm >/dev/null 2>&1 || die "构建 admin-client 需要 pnpm"
    log_info "[1/3] 构建独立管理控制台 (client/admin-client -> backend/internal/adminui/dist)..."
    (
      cd "$PROJECT_ROOT/client/admin-client"
      if [[ ! -d node_modules ]]; then
        pnpm install --frozen-lockfile
      fi
      pnpm build
    )
    log_ok "admin-client 构建完成"
  fi

  if [[ "$skip_api" -eq 0 ]]; then
    command -v go >/dev/null 2>&1 || die "构建后端需要 Go (>= 1.24)"
    log_info "[2/3] 编译后端 API 二进制 (backend/bin/api)..."
    (
      cd "$PROJECT_ROOT/backend"
      mkdir -p bin
      go build -trimpath -o ./bin/api ./cmd/api
    )
    log_ok "backend/bin/api 编译完成"
  fi

  if [[ "$skip_web" -eq 0 ]]; then
    command -v npm >/dev/null 2>&1 || die "构建 web-client 需要 npm"
    log_info "[3/3] 构建 Study OS 前端 (client/web-client/dist)..."
    (
      cd "$PROJECT_ROOT/client/web-client"
      if [[ ! -d node_modules ]]; then
        npm ci --no-audit --no-fund
      fi
      npm run build
    )
    log_ok "web-client 构建完成"
  fi
}

stop_proc() {
  local name="$1" pid_file="$2"
  local pid
  pid="$(read_pid "$pid_file")"
  if [[ -z "$pid" ]]; then
    return 0
  fi
  if ! is_pid_running "$pid"; then
    rm -f "$pid_file"
    return 0
  fi
  log_info "正在停止 $name (PID=$pid)..."
  kill -TERM "$pid" 2>/dev/null || true
  local i=0
  while is_pid_running "$pid" && (( i < 16 )); do
    sleep 0.5
    i=$((i + 1))
  done
  if is_pid_running "$pid"; then
    log_warn "$name 未在 8s 内退出，发送 SIGKILL"
    kill -KILL "$pid" 2>/dev/null || true
  fi
  rm -f "$pid_file"
  log_ok "$name 已停止"
}

start_local() {
  local web_mode="prod"
  local no_build=0
  local no_dws=0
  local with_docker_db=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --prod) web_mode="prod"; shift ;;
      --dev)  web_mode="dev"; shift ;;
      --no-build) no_build=1; shift ;;
      --no-dws) no_dws=1; shift ;;
      --with-docker-db) with_docker_db=1; shift ;;
      *) die "未知 up 选项: $1" ;;
    esac
  done

  load_env
  check_repo_layout

  if [[ "$no_dws" -eq 1 || "${DISABLE_DWS:-false}" == "true" ]]; then
    DWS_BINARY=""
    DWS_BINARY_SHA256=""
    log_info "已按参数禁用钉钉 DWS 模块（--no-dws / DISABLE_DWS=true）"
  elif [[ -z "${DWS_BINARY:-}" ]]; then
    log_info "尚未配置 DWS_BINARY，自动下载固定版本官方 dws v1.0.65 并校验 SHA-256..."
    "$DEPLOY_DIR/scripts/dws.sh" install --write-env
    load_env
  fi

  validate_env local

  local api_port="${API_PORT:-2611}"
  local web_port="${LOCAL_WEB_PORT:-5173}"
  local api_origin="http://127.0.0.1:${api_port}"

  if [[ "$with_docker_db" -eq 1 ]]; then
    "$DEPLOY_DIR/scripts/docker.sh" db-up
  fi

  if [[ "$no_build" -eq 0 ]]; then
    if [[ "$web_mode" == "dev" ]]; then
      build_all --skip-web
    else
      build_all
    fi
  elif [[ ! -x "$PROJECT_ROOT/backend/bin/api" ]]; then
    die "未找到 $PROJECT_ROOT/backend/bin/api，请去掉 --no-build 或先执行 ./deploy.sh local build"
  fi

  mkdir -p "$LOG_DIR"

  # Start API if not already running
  local api_pid
  api_pid="$(read_pid "$API_PID_FILE")"
  if is_pid_running "$api_pid"; then
    log_warn "后端 API 已在运行 (PID=$api_pid)，跳过重复启动"
  else
    rm -f "$API_PID_FILE"
    if port_in_use "$api_port"; then
      die "端口 $api_port 已被其他进程占用。请释放端口或在 deploy/.env 中调整 API_PORT。"
    fi
    log_info "启动本地后端 API (127.0.0.1:${api_port}, API_ONLY=${API_ONLY:-false}, REFRESH_PAUSED=${REFRESH_PAUSED:-true})..."
    (
      cd "$PROJECT_ROOT/backend"
      nohup env \
        HTTP_ADDR="127.0.0.1:${api_port}" \
        PUBLIC_ORIGIN="${api_origin}" \
        COOKIE_SECURE="${COOKIE_SECURE:-false}" \
        API_ONLY="${API_ONLY:-false}" \
        REFRESH_PAUSED="${REFRESH_PAUSED:-true}" \
        REFRESH_INTERVAL="${REFRESH_INTERVAL:-10m}" \
        AGENT_DEMO_ENABLED="${AGENT_DEMO_ENABLED:-false}" \
        DATABASE_URL="${DATABASE_URL}" \
        CREDENTIAL_KEY="${CREDENTIAL_KEY}" \
        BOOTSTRAP_ADMIN_USERNAME="${BOOTSTRAP_ADMIN_USERNAME:-}" \
        BOOTSTRAP_ADMIN_PASSWORD="${BOOTSTRAP_ADMIN_PASSWORD:-}" \
        DWS_BINARY="${DWS_BINARY:-}" \
        DWS_BINARY_SHA256="${DWS_BINARY_SHA256:-}" \
        DWS_WORKSPACE_ROOT="${DWS_WORKSPACE_ROOT:-/dev/shm}" \
        DWS_POLL_INTERVAL="${DWS_POLL_INTERVAL:-10m}" \
        DWS_COMMAND_TIMEOUT="${DWS_COMMAND_TIMEOUT:-45s}" \
        ./bin/api >>"$API_LOG" 2>&1 &
      echo $! > "$API_PID_FILE"
    )
    if ! wait_http_health "${api_origin}/api/v1/health" "本地后端 API" 45; then
      log_err "最近后端日志 ($API_LOG):"
      tail -n 30 "$API_LOG" >&2 || true
      stop_proc "后端 API" "$API_PID_FILE"
      exit 1
    fi
  fi

  # Start Web client if not already running
  local web_pid
  web_pid="$(read_pid "$WEB_PID_FILE")"
  if is_pid_running "$web_pid"; then
    log_warn "Study OS 前端已在运行 (PID=$web_pid)，跳过重复启动"
  else
    rm -f "$WEB_PID_FILE"
    if port_in_use "$web_port"; then
      die "端口 $web_port 已被其他进程占用。请释放端口或在 deploy/.env 中调整 LOCAL_WEB_PORT。"
    fi
    (
      cd "$PROJECT_ROOT/client/web-client"
      if [[ ! -d node_modules ]]; then
        npm ci --no-audit --no-fund
      fi
      if [[ "$web_mode" == "dev" ]]; then
        log_info "启动 Study OS 前端开发服务器 (Vite HMR :${web_port})..."
        nohup env \
          HAA_API_TARGET="${api_origin}" \
          HAA_BACKEND_ORIGIN="${api_origin}" \
          npx vite --host 0.0.0.0 --port "${web_port}" --strictPort >>"$WEB_LOG" 2>&1 &
      else
        log_info "启动 Study OS 前端生产预览服务器 (Vite Preview :${web_port})..."
        nohup env \
          HAA_API_TARGET="${api_origin}" \
          HAA_BACKEND_ORIGIN="${api_origin}" \
          npx vite preview --host 0.0.0.0 --port "${web_port}" --strictPort >>"$WEB_LOG" 2>&1 &
      fi
      echo $! > "$WEB_PID_FILE"
    )
    if ! wait_http_health "http://127.0.0.1:${web_port}/" "Study OS 前端" 30; then
      log_err "最近前端日志 ($WEB_LOG):"
      tail -n 30 "$WEB_LOG" >&2 || true
      stop_proc "Study OS 前端" "$WEB_PID_FILE"
      exit 1
    fi
  fi

  local admin_note="未配置 BOOTSTRAP_ADMIN_USERNAME"
  if [[ -n "${BOOTSTRAP_ADMIN_USERNAME:-}" ]]; then
    local admin_rc=0
    "$DEPLOY_DIR/scripts/admin.sh" verify --mode local --quiet || admin_rc=$?
    if [[ "$admin_rc" -eq 0 ]]; then
      admin_note="${BOOTSTRAP_ADMIN_USERNAME}（已初始化并验证可登录，密码见 deploy/.env）"
    elif [[ "$admin_rc" -eq 2 ]]; then
      admin_note="数据库已存在既有管理员（未覆盖，请使用原管理员账号登录）"
    else
      admin_note="${BOOTSTRAP_ADMIN_USERNAME}（请运行 ./deploy.sh admin verify 检查）"
    fi
  fi

  log_ok "本地部署启动成功！"
  printf '\n  Study OS 前台 : http://localhost:%s/  (%s 模式)\n  管理控制台     : http://localhost:%s/admin\n  管理员账号     : %s\n  后端直连健康   : %s/api/v1/health\n  定时刷新状态   : REFRESH_PAUSED=%s\n  日志目录       : %s\n\n' \
    "$web_port" "$web_mode" "$web_port" "$admin_note" "$api_origin" "${REFRESH_PAUSED:-true}" "$LOG_DIR"
}

show_status() {
  local api_port="2611" web_port="5173"
  if [[ -f "$ENV_FILE" ]]; then
    load_env
    api_port="${API_PORT:-2611}"
    web_port="${LOCAL_WEB_PORT:-5173}"
  fi

  local api_pid web_pid
  api_pid="$(read_pid "$API_PID_FILE")"
  web_pid="$(read_pid "$WEB_PID_FILE")"

  if is_pid_running "$api_pid"; then
    log_ok "后端 API 运行中 (PID=$api_pid, 端口 $api_port)"
  else
    log_warn "后端 API 未由 deploy 脚本托管运行"
  fi

  if is_pid_running "$web_pid"; then
    log_ok "Study OS 前端运行中 (PID=$web_pid, 端口 $web_port)"
  else
    log_warn "Study OS 前端未由 deploy 脚本托管运行"
  fi

  if curl -fsS --max-time 2 "http://127.0.0.1:${api_port}/api/v1/health" >/dev/null 2>&1; then
    log_ok "API 健康检查通过: http://127.0.0.1:${api_port}/api/v1/health"
  else
    log_warn "API 健康检查未响应: http://127.0.0.1:${api_port}/api/v1/health"
  fi

  if curl -fsS --max-time 2 "http://127.0.0.1:${web_port}/" >/dev/null 2>&1; then
    log_ok "前端入口可访问: http://127.0.0.1:${web_port}/"
  else
    log_warn "前端入口未响应: http://127.0.0.1:${web_port}/"
  fi
}

CMD="${1:-help}"
shift || true

case "$CMD" in
  -h|--help|help)
    usage; exit 0 ;;
  build)
    if [[ -f "$ENV_FILE" ]]; then load_env; fi
    build_all "$@" ;;
  up|start)
    start_local "$@" ;;
  down|stop)
    stop_proc "Study OS 前端" "$WEB_PID_FILE"
    stop_proc "后端 API" "$API_PID_FILE" ;;
  restart)
    stop_proc "Study OS 前端" "$WEB_PID_FILE"
    stop_proc "后端 API" "$API_PID_FILE"
    start_local --no-build "$@" ;;
  status)
    show_status ;;
  logs)
    target="${1:-all}"
    mkdir -p "$LOG_DIR"
    touch "$API_LOG" "$WEB_LOG"
    case "$target" in
      api) tail -n 100 -f "$API_LOG" ;;
      web) tail -n 100 -f "$WEB_LOG" ;;
      all) tail -n 60 -f "$API_LOG" "$WEB_LOG" ;;
      *) die "未知日志目标: $target（可选: api / web / all）" ;;
    esac
    ;;
  *)
    die "未知 local 子命令: $CMD（使用 ./deploy.sh local --help 查看用法）" ;;
esac
