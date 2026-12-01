#!/usr/bin/env bash
# Preflight environment checker for Docker and/or Local deployment modes.

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

MODE="${1:-all}"
[[ "$MODE" == "all" || "$MODE" == "docker" || "$MODE" == "local" ]] || die "用法: ./deploy.sh doctor [all|docker|local]"

FAILURES=0
pass() { log_ok "$*"; }
fail() { log_err "$*"; FAILURES=$((FAILURES + 1)); }

log_info "开始执行部署环境自检 (mode=$MODE)..."

# 1. Source layout check
if [[ -f "$ENV_FILE" ]]; then
  load_env
  pass "已加载配置文件: $ENV_FILE"
  perms="$(stat -c '%a' "$ENV_FILE" 2>/dev/null || stat -f '%Lp' "$ENV_FILE" 2>/dev/null || echo "")"
  if [[ -n "$perms" && "$perms" != "600" && "$perms" != "400" ]]; then
    log_warn "$ENV_FILE 权限为 $perms，建议执行 chmod 600 $ENV_FILE"
  fi
else
  resolve_project_root
  fail "缺少 $ENV_FILE（请先运行 ./deploy.sh init）"
fi

for rel in "agent/framework/go.mod" "backend/go.mod" "client/web-client/package.json" "client/admin-client/package.json"; do
  if [[ -f "$PROJECT_ROOT/$rel" ]]; then
    pass "源码就绪: $rel"
  else
    fail "缺少源码: $PROJECT_ROOT/$rel"
  fi
done

if [[ -f "$ENV_FILE" ]]; then
  if validate_credential_key "${CREDENTIAL_KEY:-}"; then
    pass "CREDENTIAL_KEY 格式合法 (32-byte base64)"
  else
    fail "CREDENTIAL_KEY 无效或为占位符"
  fi
  if validate_admin_credentials "${BOOTSTRAP_ADMIN_USERNAME:-}" "${BOOTSTRAP_ADMIN_PASSWORD:-}"; then
    pass "初始管理员配置有效 (BOOTSTRAP_ADMIN_USERNAME=${BOOTSTRAP_ADMIN_USERNAME})"
  else
    fail "初始管理员配置无效或缺失（需 3-32 位用户名与 12-72 位密码）"
  fi
fi

# 2. Docker mode checks
if [[ "$MODE" == "docker" || "$MODE" == "all" ]]; then
  log_info "--- Docker 模式检查 ---"
  if command -v docker >/dev/null 2>&1; then
    pass "Docker CLI: $(docker --version)"
    if docker compose version >/dev/null 2>&1; then
      pass "Docker Compose: $(docker compose version --short 2>/dev/null || docker compose version)"
    elif command -v docker-compose >/dev/null 2>&1; then
      pass "Docker Compose (v1): $(docker-compose --version)"
    else
      fail "未找到 docker compose"
    fi
    if docker info >/dev/null 2>&1; then
      pass "Docker Daemon 可连接"
    else
      fail "无法连接 Docker Daemon（检查服务状态或当前用户是否已加入 docker 组）"
    fi
  else
    fail "未安装 docker"
  fi

  if [[ -f "$ENV_FILE" && -n "${DWS_HOST_BINARY:-}" ]]; then
    if [[ -x "${DWS_HOST_BINARY}" ]]; then
      actual_sha="$(sha256sum "${DWS_HOST_BINARY}" | awk '{print $1}')"
      if [[ -n "${DWS_BINARY_SHA256:-}" && "$actual_sha" == "${DWS_BINARY_SHA256}" ]]; then
        pass "DWS_HOST_BINARY 存在且 SHA256 校验通过"
      else
        fail "DWS_HOST_BINARY 的 SHA256 与 DWS_BINARY_SHA256 不匹配"
      fi
    else
      fail "DWS_HOST_BINARY 不可执行或不存在: ${DWS_HOST_BINARY}"
    fi
  fi
fi

# 3. Local mode checks
if [[ "$MODE" == "local" || "$MODE" == "all" ]]; then
  log_info "--- 本地模式检查 ---"
  if command -v go >/dev/null 2>&1; then
    pass "Go: $(go version)"
  else
    fail "未安装 Go (>= 1.24)"
  fi
  if command -v node >/dev/null 2>&1; then
    pass "Node.js: $(node --version)"
  else
    fail "未安装 Node.js (>= 20)"
  fi
  if command -v npm >/dev/null 2>&1; then
    pass "npm: $(npm --version)"
  else
    fail "未安装 npm"
  fi
  if command -v pnpm >/dev/null 2>&1; then
    pass "pnpm: $(pnpm --version)"
  else
    fail "未安装 pnpm（构建 admin-client 需要 pnpm）"
  fi
  if command -v curl >/dev/null 2>&1; then
    pass "curl 可用"
  else
    fail "未安装 curl（健康检查需要 curl）"
  fi

  if [[ -f "$ENV_FILE" ]]; then
    if [[ -n "${DATABASE_URL:-}" && "${DATABASE_URL}" != *CHANGE_ME* ]]; then
      pass "DATABASE_URL 已配置"
    else
      fail "DATABASE_URL 未配置或仍为占位符"
    fi
    if [[ -n "${DWS_BINARY:-}" ]]; then
      if [[ -x "${DWS_BINARY}" ]]; then
        actual_sha="$(sha256sum "${DWS_BINARY}" | awk '{print $1}')"
        if [[ -n "${DWS_BINARY_SHA256:-}" && "$actual_sha" == "${DWS_BINARY_SHA256}" ]]; then
          pass "DWS_BINARY 存在且 SHA256 校验通过"
        else
          fail "DWS_BINARY 的 SHA256 与 DWS_BINARY_SHA256 不匹配"
        fi
      else
        fail "DWS_BINARY 不可执行或不存在: ${DWS_BINARY}"
      fi
    else
      log_info "DWS_BINARY 留空（将跳过钉钉 DWS 模块，其余模块正常运行）"
    fi
  fi
fi

if [[ "$FAILURES" -gt 0 ]]; then
  die "环境自检未通过（共 $FAILURES 项错误），请按上述提示修复。"
fi
log_ok "全部检查通过！"
