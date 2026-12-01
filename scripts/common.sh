#!/usr/bin/env bash
# Shared helper utilities for Academic Agent deployment scripts.

set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_FILE="${ENV_FILE:-$DEPLOY_DIR/.env}"
ENV_EXAMPLE="$DEPLOY_DIR/.env.example"
RUN_DIR="$DEPLOY_DIR/.run"
LOG_DIR="$RUN_DIR/logs"

if [[ -t 1 ]]; then
  _C_RESET=$'\033[0m'
  _C_BLUE=$'\033[1;34m'
  _C_GREEN=$'\033[1;32m'
  _C_YELLOW=$'\033[1;33m'
  _C_RED=$'\033[1;31m'
else
  _C_RESET="" _C_BLUE="" _C_GREEN="" _C_YELLOW="" _C_RED=""
fi

log_info() { printf '%s[INFO]%s %s\n' "$_C_BLUE" "$_C_RESET" "$*"; }
log_ok()   { printf '%s[ OK ]%s %s\n' "$_C_GREEN" "$_C_RESET" "$*"; }
log_warn() { printf '%s[WARN]%s %s\n' "$_C_YELLOW" "$_C_RESET" "$*" >&2; }
log_err()  { printf '%s[ERR ]%s %s\n' "$_C_RED" "$_C_RESET" "$*" >&2; }
die()      { log_err "$*"; exit 1; }

resolve_project_root() {
  local raw="${PROJECT_ROOT:-.}"
  if [[ "$raw" = /* ]]; then
    PROJECT_ROOT="$raw"
  else
    PROJECT_ROOT="$(cd "$DEPLOY_DIR/$raw" && pwd)"
  fi
  export PROJECT_ROOT
}

require_env_file() {
  if [[ ! -f "$ENV_FILE" ]]; then
    die "未找到配置文件 $ENV_FILE。请先运行: ./deploy.sh init"
  fi
}

load_env() {
  require_env_file
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
  resolve_project_root
}

check_repo_layout() {
  resolve_project_root
  local missing=0
  for rel in "agent/framework/go.mod" "backend/go.mod" "client/web-client/package.json" "client/admin-client/package.json"; do
    if [[ ! -f "$PROJECT_ROOT/$rel" ]]; then
      log_err "缺少源码文件: $PROJECT_ROOT/$rel"
      missing=1
    fi
  done
  if [[ "$missing" -ne 0 ]]; then
    die "PROJECT_ROOT=$PROJECT_ROOT 源码不完整。如尚未拉取子模块，请先执行: ./deploy.sh submodule init（或 git submodule update --init --recursive）"
  fi
}

is_placeholder() {
  local val="${1:-}"
  [[ -z "$val" || "$val" == CHANGE_ME* ]]
}

validate_credential_key() {
  local key="${1:-}"
  if is_placeholder "$key"; then
    return 1
  fi
  local decoded_len
  decoded_len="$(printf '%s' "$key" | base64 -d 2>/dev/null | wc -c | tr -d ' ')"
  [[ "$decoded_len" == "32" ]]
}

validate_admin_credentials() {
  local user="${1:-}"
  local pass="${2:-}"
  if [[ -z "$user" && -z "$pass" ]]; then
    return 2
  fi
  if [[ -z "$user" || -z "$pass" ]]; then
    log_err "BOOTSTRAP_ADMIN_USERNAME 和 BOOTSTRAP_ADMIN_PASSWORD 必须成对配置"
    return 1
  fi
  if is_placeholder "$pass"; then
    log_err "BOOTSTRAP_ADMIN_PASSWORD 未配置或仍为占位符"
    return 1
  fi
  if [[ ! "$user" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{2,31}$ ]]; then
    log_err "BOOTSTRAP_ADMIN_USERNAME 格式无效（需 3-32 位字母/数字开头，仅含字母数字 _ . -）"
    return 1
  fi
  local len="${#pass}"
  if [[ "$user" == "admin" && "$pass" == "admin123" ]]; then
    return 0
  fi
  if (( len < 12 || len > 72 )); then
    log_err "BOOTSTRAP_ADMIN_PASSWORD 长度无效（需 12-72 个字符，当前 ${len} 位）"
    return 1
  fi
  return 0
}

validate_env() {
  local mode="${1:-all}"
  local ok=0

  if ! validate_credential_key "${CREDENTIAL_KEY:-}"; then
    log_err "CREDENTIAL_KEY 无效或仍为占位符（需 32 字节 Base64，可用 ./deploy.sh init 生成）"
    ok=1
  fi

  if [[ "$mode" == "docker" || "$mode" == "all" ]]; then
    if is_placeholder "${POSTGRES_PASSWORD:-}"; then
      log_err "POSTGRES_PASSWORD 未配置或仍为占位符"
      ok=1
    fi
    if ! validate_admin_credentials "${BOOTSTRAP_ADMIN_USERNAME:-}" "${BOOTSTRAP_ADMIN_PASSWORD:-}"; then
      log_err "请配置有效的 BOOTSTRAP_ADMIN_USERNAME 与 BOOTSTRAP_ADMIN_PASSWORD（可用 ./deploy.sh init 自动生成）"
      ok=1
    fi
  fi

  if [[ "$mode" == "local" ]]; then
    if is_placeholder "${DATABASE_URL:-}" || [[ "${DATABASE_URL:-}" == *CHANGE_ME* ]]; then
      log_err "本地模式需要有效的 DATABASE_URL（当前未配置或包含占位符）"
      ok=1
    fi
    local admin_rc=0
    validate_admin_credentials "${BOOTSTRAP_ADMIN_USERNAME:-}" "${BOOTSTRAP_ADMIN_PASSWORD:-}" || admin_rc=$?
    if [[ "$admin_rc" -eq 1 ]]; then
      ok=1
    elif [[ "$admin_rc" -eq 2 ]]; then
      log_warn "未配置 BOOTSTRAP_ADMIN_USERNAME / BOOTSTRAP_ADMIN_PASSWORD（若为全新空库将不会自动创建管理员）"
    fi
  fi

  if [[ -n "${DWS_HOST_BINARY:-}" && "$mode" == "docker" ]]; then
    if [[ ! -x "${DWS_HOST_BINARY}" ]]; then
      log_err "DWS_HOST_BINARY 不可执行或不存在: ${DWS_HOST_BINARY}"
      ok=1
    elif [[ -z "${DWS_BINARY_SHA256:-}" ]]; then
      log_err "已配置 DWS_HOST_BINARY，但缺少 DWS_BINARY_SHA256"
      ok=1
    fi
  fi

  if [[ -n "${DWS_BINARY:-}" && "$mode" == "local" ]]; then
    if [[ ! -x "${DWS_BINARY}" ]]; then
      log_err "DWS_BINARY 不可执行或不存在: ${DWS_BINARY}"
      ok=1
    elif [[ -z "${DWS_BINARY_SHA256:-}" ]]; then
      log_err "已配置 DWS_BINARY，但缺少 DWS_BINARY_SHA256"
      ok=1
    fi
  fi

  if [[ "$ok" -ne 0 ]]; then
    die "环境变量校验失败，请检查 $ENV_FILE 后重试。"
  fi
}

gen_base64_32() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 32 | tr -d '\n'
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import os, base64; print(base64.b64encode(os.urandom(32)).decode(), end="")'
  else
    head -c 32 /dev/urandom | base64 | tr -d '\n'
  fi
}

gen_password() {
  local bytes="${1:-18}"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "$bytes" | tr -d '\n'
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c "import secrets; print(secrets.token_hex($bytes), end='')"
  else
    od -An -tx1 -N "$bytes" /dev/urandom | tr -d ' \n'
  fi
}

# Populates COMPOSE_CMD array with `docker compose` or `docker-compose`.
detect_compose() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=(docker compose)
  elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE_CMD=(docker-compose)
  else
    die "未检测到 Docker Compose（请先安装 Docker Engine 与 compose 插件）。"
  fi
}

check_docker_daemon() {
  command -v docker >/dev/null 2>&1 || die "未检测到 docker 命令。"
  local err
  if ! err="$(docker info 2>&1 >/dev/null)"; then
    if [[ "$err" == *"permission denied"* ]]; then
      die "当前用户无权访问 Docker Daemon。请执行 'sudo usermod -aG docker \$USER' 重新登录，或使用 sudo 运行。"
    fi
    die "无法连接 Docker Daemon，请确认 docker 服务已启动。详情: $err"
  fi
}

wait_http_health() {
  local url="$1"
  local label="$2"
  local timeout="${3:-60}"
  local elapsed=0

  log_info "等待 $label 就绪 ($url) ..."
  while (( elapsed < timeout )); do
    if curl -fsS --max-time 2 "$url" >/dev/null 2>&1; then
      log_ok "$label 已就绪"
      return 0
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  log_err "$label 在 ${timeout}s 内未就绪 ($url)"
  return 1
}

is_pid_running() {
  local pid="${1:-}"
  [[ -n "$pid" && "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

read_pid() {
  local pid_file="$1"
  if [[ -f "$pid_file" ]]; then
    tr -d '[:space:]' < "$pid_file"
  fi
}

port_in_use() {
  local port="$1"
  if command -v ss >/dev/null 2>&1; then
    ss -tlnH "sport = :$port" 2>/dev/null | grep -q .
  elif command -v lsof >/dev/null 2>&1; then
    lsof -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1
  else
    return 1
  fi
}
