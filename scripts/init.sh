#!/usr/bin/env bash
# Initialize deploy/.env with secure random defaults (never prints secrets).

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

FORCE=0
MODE="docker"
SYNC_BACKEND_ENV=0
CUSTOM_WEB_PORT=""
CUSTOM_API_PORT=""
CUSTOM_ADMIN_USER=""
CUSTOM_ADMIN_PASS=""
PROMPT_ADMIN=0

usage() {
  cat <<'EOF'
用法: ./deploy.sh init [选项]

选项:
  --mode <docker|local>      预设默认 PUBLIC_ORIGIN（默认: docker）
  --web-port <端口>          覆盖对外前端端口（docker 默认 8080，local 默认 5173）
  --api-port <端口>          覆盖后端 API 端口（默认 2611）
  --admin-user <用户名>      指定初始管理员用户名（默认: admin，3-32 位）
  --admin-password <密码>    指定初始管理员密码（12-72 位；留空则自动生成强随机密码）
  --prompt-admin             交互式输入初始管理员用户名与密码（密码隐藏输入）
  --sync-backend-env         从 backend/.env 复用现有 DATABASE_URL / CREDENTIAL_KEY / DWS 配置
  --force                    覆盖已存在的 deploy/.env
  -h, --help                 显示此帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE="${2:-}"; shift 2 ;;
    --web-port)
      CUSTOM_WEB_PORT="${2:-}"; shift 2 ;;
    --api-port)
      CUSTOM_API_PORT="${2:-}"; shift 2 ;;
    --admin-user)
      CUSTOM_ADMIN_USER="${2:-}"; shift 2 ;;
    --admin-password)
      CUSTOM_ADMIN_PASS="${2:-}"; shift 2 ;;
    --prompt-admin)
      PROMPT_ADMIN=1; shift ;;
    --sync-backend-env)
      SYNC_BACKEND_ENV=1; shift ;;
    --force)
      FORCE=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      die "未知参数: $1（使用 --help 查看用法）" ;;
  esac
done

[[ "$MODE" == "docker" || "$MODE" == "local" ]] || die "--mode 仅支持 docker 或 local"

if [[ -f "$ENV_FILE" && "$FORCE" -ne 1 ]]; then
  log_warn "配置文件已存在: $ENV_FILE（如需重新生成请传入 --force）"
  exit 0
fi

resolve_project_root

PG_USER="academic"
PG_DB="academic"
PG_PORT="5432"
PG_PASS="$(gen_password 16)"
CRED_KEY="$(gen_base64_32)"
ADMIN_USER="admin"
ADMIN_PASS="$(gen_password 14)"
WEB_PORT="${CUSTOM_WEB_PORT:-8080}"
LOCAL_WEB_PORT="${CUSTOM_WEB_PORT:-5173}"
API_PORT="${CUSTOM_API_PORT:-2611}"
DB_URL="postgres://${PG_USER}:${PG_PASS}@127.0.0.1:${PG_PORT}/${PG_DB}?sslmode=disable"
DWS_HOST_BIN=""
DWS_BIN=""
DWS_SHA=""
REFRESH_INT="10m"

if [[ "$MODE" == "local" ]]; then
  PUB_ORIGIN="http://127.0.0.1:${API_PORT}"
else
  PUB_ORIGIN="http://localhost:${WEB_PORT}"
fi

if [[ "$SYNC_BACKEND_ENV" -eq 1 ]]; then
  BACKEND_ENV="$PROJECT_ROOT/backend/.env"
  if [[ ! -f "$BACKEND_ENV" && -f "$DEPLOY_DIR/../backend/.env" ]]; then
    BACKEND_ENV="$DEPLOY_DIR/../backend/.env"
  fi
  [[ -f "$BACKEND_ENV" ]] || die "未找到 backend/.env，无法执行 --sync-backend-env"
  log_info "从 $BACKEND_ENV 同步已有数据库、密钥与 DWS 配置（不打印任何明文密钥）..."
  # Read into a subshell-isolated helper without printing values
  read_env_key() {
    local file="$1" key="$2"
    awk -F= -v k="$key" '$1 == k { sub(/^[^=]*=/, ""); gsub(/^["'\'']|["'\'']$/, ""); print; exit }' "$file"
  }
  v="$(read_env_key "$BACKEND_ENV" POSTGRES_USER)"; [[ -n "$v" ]] && PG_USER="$v"
  v="$(read_env_key "$BACKEND_ENV" POSTGRES_PASSWORD)"; [[ -n "$v" ]] && PG_PASS="$v"
  v="$(read_env_key "$BACKEND_ENV" POSTGRES_DB)"; [[ -n "$v" ]] && PG_DB="$v"
  v="$(read_env_key "$BACKEND_ENV" POSTGRES_PORT)"; [[ -n "$v" ]] && PG_PORT="$v"
  v="$(read_env_key "$BACKEND_ENV" DATABASE_URL)"; [[ -n "$v" ]] && DB_URL="$v"
  v="$(read_env_key "$BACKEND_ENV" CREDENTIAL_KEY)"; [[ -n "$v" ]] && CRED_KEY="$v"
  v="$(read_env_key "$BACKEND_ENV" BOOTSTRAP_ADMIN_USERNAME)"; [[ -n "$v" ]] && ADMIN_USER="$v"
  v="$(read_env_key "$BACKEND_ENV" BOOTSTRAP_ADMIN_PASSWORD)"; [[ -n "$v" ]] && ADMIN_PASS="$v"
  v="$(read_env_key "$BACKEND_ENV" DWS_BINARY)"; if [[ -n "$v" ]]; then DWS_BIN="$v"; DWS_HOST_BIN="$v"; fi
  v="$(read_env_key "$BACKEND_ENV" DWS_BINARY_SHA256)"; [[ -n "$v" ]] && DWS_SHA="$v"
  v="$(read_env_key "$BACKEND_ENV" REFRESH_INTERVAL)"; [[ -n "$v" ]] && REFRESH_INT="$v"
fi

if [[ "$PROMPT_ADMIN" -eq 1 ]]; then
  [[ -t 0 ]] || die "--prompt-admin 需要在交互式终端中使用"
  read -rp "初始管理员用户名 [默认 ${ADMIN_USER}]: " input_user
  [[ -n "$input_user" ]] && CUSTOM_ADMIN_USER="$input_user"
  read -rsp "初始管理员密码（12-72 位，留空自动生成随机强密码）: " input_pass
  printf '\n'
  if [[ -n "$input_pass" ]]; then
    read -rsp "再次确认管理员密码: " input_pass2
    printf '\n'
    [[ "$input_pass" == "$input_pass2" ]] || die "两次输入的管理员密码不一致"
    CUSTOM_ADMIN_PASS="$input_pass"
  fi
fi

[[ -n "$CUSTOM_ADMIN_USER" ]] && ADMIN_USER="$CUSTOM_ADMIN_USER"
[[ -n "$CUSTOM_ADMIN_PASS" ]] && ADMIN_PASS="$CUSTOM_ADMIN_PASS"
validate_admin_credentials "$ADMIN_USER" "$ADMIN_PASS" || die "初始管理员账号或密码不符合要求"

umask 077
cat > "$ENV_FILE" <<EOF
# Academic Agent 部署配置（由 ./deploy.sh init 自动生成，权限 600，切勿提交到 Git）
# 默认使用本仓库内置的 4 个 Git Submodule；如需指向外部源码目录可取消注释
# PROJECT_ROOT=.

WEB_PORT=${WEB_PORT}
LOCAL_WEB_PORT=${LOCAL_WEB_PORT}
API_PORT=${API_PORT}
PUBLIC_ORIGIN=${PUB_ORIGIN}
COOKIE_SECURE=false

API_ONLY=false
REFRESH_PAUSED=true
REFRESH_INTERVAL=${REFRESH_INT}
AGENT_DEMO_ENABLED=false

POSTGRES_USER=${PG_USER}
POSTGRES_PASSWORD=${PG_PASS}
POSTGRES_DB=${PG_DB}
POSTGRES_PORT=${PG_PORT}
DATABASE_URL=${DB_URL}

CREDENTIAL_KEY=${CRED_KEY}
BOOTSTRAP_ADMIN_USERNAME=${ADMIN_USER}
BOOTSTRAP_ADMIN_PASSWORD=${ADMIN_PASS}

DWS_HOST_BINARY=${DWS_HOST_BIN}
DWS_BINARY=${DWS_BIN}
DWS_BINARY_SHA256=${DWS_SHA}
DWS_WORKSPACE_ROOT=/dev/shm
DWS_POLL_INTERVAL=10m
DWS_COMMAND_TIMEOUT=45s
EOF
chmod 600 "$ENV_FILE"

log_ok "已生成配置文件: $ENV_FILE (权限 600)"
log_info "预设模式: $MODE | Docker 前端端口: $WEB_PORT | 本地前端端口: $LOCAL_WEB_PORT | 后端端口: $API_PORT"
log_info "安全凭据已写入 $ENV_FILE（管理员账号名: $ADMIN_USER，密码与加密密钥请直接查看该文件）"
log_info "下一步："
if [[ "$MODE" == "docker" ]]; then
  printf '  ./deploy.sh doctor docker\n  ./deploy.sh docker up --build\n'
else
  printf '  ./deploy.sh doctor local\n  ./deploy.sh local up\n'
fi
