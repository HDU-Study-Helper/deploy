#!/usr/bin/env bash
# Administrator initialization, login verification, and creation helper.
# Never prints passwords or session tokens to stdout/stderr.

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

usage() {
  cat <<'EOF'
用法: ./deploy.sh admin <命令> [选项]

命令:
  init   [--mode docker|local]
                          检查配置并在需要时启动后端完成初始管理员建账与登录校验
  verify [--mode docker|local] [--quiet]
                          使用 deploy/.env 中的 BOOTSTRAP_ADMIN_* 校验管理员登录并立即退出会话
  create --username <用户名> [--password <密码>] [--display-name <显示名>] [--mode docker|local]
                          使用已初始化的管理员账号额外创建一个管理员账号
EOF
}

resolve_endpoint() {
  local mode="${1:-auto}"
  local local_url="http://127.0.0.1:${API_PORT:-2611}"
  local docker_url="http://127.0.0.1:${WEB_PORT:-8080}"

  if [[ "$mode" == "local" ]]; then
    API_BASE="$local_url"
    API_ORIGIN="$local_url"
    return 0
  fi
  if [[ "$mode" == "docker" ]]; then
    API_BASE="$docker_url"
    API_ORIGIN="${PUBLIC_ORIGIN:-http://localhost:${WEB_PORT:-8080}}"
    return 0
  fi

  if curl -fsS --max-time 2 "${local_url}/api/v1/health" >/dev/null 2>&1; then
    API_BASE="$local_url"
    API_ORIGIN="$local_url"
  elif curl -fsS --max-time 2 "${docker_url}/api/v1/health" >/dev/null 2>&1; then
    API_BASE="$docker_url"
    API_ORIGIN="${PUBLIC_ORIGIN:-http://localhost:${WEB_PORT:-8080}}"
  else
    return 1
  fi
}

json_escape() {
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json, sys; print(json.dumps(sys.stdin.read()), end="")'
  else
    # Fallback minimal escaping for printable ASCII credentials
    sed 's/\\/\\\\/g; s/"/\\"/g' | awk '{printf "\"%s\"", $0}'
  fi
}

extract_csrf() {
  local cookie_file="$1"
  awk '$6 == "academic_csrf" { print $7; exit }' "$cookie_file"
}

verify_admin() {
  local mode="auto"
  local quiet=0
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode) mode="${2:-auto}"; shift 2 ;;
      --quiet) quiet=1; shift ;;
      *) die "未知 verify 选项: $1" ;;
    esac
  done

  load_env
  validate_admin_credentials "${BOOTSTRAP_ADMIN_USERNAME:-}" "${BOOTSTRAP_ADMIN_PASSWORD:-}" \
    || die "deploy/.env 中缺少有效的 BOOTSTRAP_ADMIN_USERNAME / BOOTSTRAP_ADMIN_PASSWORD"

  if ! resolve_endpoint "$mode"; then
    [[ "$quiet" -eq 0 ]] && log_err "未检测到运行中的后端 API，请先执行 ./deploy.sh docker up 或 ./deploy.sh local up"
    return 1
  fi

  local tmp_dir cookie_file body_file
  tmp_dir="$(mktemp -d)"
  chmod 700 "$tmp_dir"
  cookie_file="$tmp_dir/cookies.txt"
  body_file="$tmp_dir/body.json"
  trap 'rm -rf "'"$tmp_dir"'"' RETURN

  local user_json pass_json payload http_code
  user_json="$(printf '%s' "$BOOTSTRAP_ADMIN_USERNAME" | json_escape)"
  pass_json="$(printf '%s' "$BOOTSTRAP_ADMIN_PASSWORD" | json_escape)"
  payload="{\"username\":${user_json},\"password\":${pass_json}}"

  http_code="$(printf '%s' "$payload" | curl -sS --max-time 10 \
    -o "$body_file" -w '%{http_code}' \
    -c "$cookie_file" \
    -H 'Content-Type: application/json' \
    -H "Origin: ${API_ORIGIN}" \
    --data-binary @- \
    "${API_BASE}/api/v1/auth/login" || echo "000")"

  if [[ "$http_code" == "200" ]] && grep -q '"role":"admin"' "$body_file"; then
    local csrf
    csrf="$(extract_csrf "$cookie_file")"
    if [[ -n "$csrf" ]]; then
      curl -sS --max-time 5 -o /dev/null \
        -b "$cookie_file" \
        -H "Origin: ${API_ORIGIN}" \
        -H "X-CSRF-Token: ${csrf}" \
        -X POST "${API_BASE}/api/v1/auth/logout" || true
    fi
    [[ "$quiet" -eq 0 ]] && log_ok "管理员账号 '${BOOTSTRAP_ADMIN_USERNAME}' 已就绪且登录验证通过 (${API_BASE})"
    return 0
  fi

  if [[ "$http_code" == "401" ]]; then
    if [[ "$quiet" -eq 0 ]]; then
      log_warn "使用 deploy/.env 中的 BOOTSTRAP_ADMIN_USERNAME='${BOOTSTRAP_ADMIN_USERNAME}' 登录返回 401。"
      log_warn "原因通常是数据库此前已存在其他管理员账号（BootstrapAdmin 仅在库中无任何管理员时创建，不会覆盖已有管理员密码）。"
    fi
    return 2
  fi

  [[ "$quiet" -eq 0 ]] && log_err "管理员登录校验失败 (HTTP ${http_code} @ ${API_BASE})"
  return 1
}

init_admin() {
  local mode="auto"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode) mode="${2:-auto}"; shift 2 ;;
      *) die "未知 init 选项: $1" ;;
    esac
  done

  load_env
  validate_admin_credentials "${BOOTSTRAP_ADMIN_USERNAME:-}" "${BOOTSTRAP_ADMIN_PASSWORD:-}" \
    || die "请先通过 ./deploy.sh init --prompt-admin 或编辑 $ENV_FILE 配置有效的初始管理员账号与密码"

  if ! resolve_endpoint "$mode"; then
    if [[ "$mode" == "docker" ]]; then
      log_info "后端容器尚未运行，正在启动 postgres 与 api 以执行数据库迁移与管理员初始化..."
      "$DEPLOY_DIR/scripts/docker.sh" db-up
      detect_compose
      "${COMPOSE_CMD[@]}" --env-file "$ENV_FILE" -f "$DEPLOY_DIR/docker/compose.yaml" up -d api
      wait_http_health "http://127.0.0.1:${API_PORT:-2611}/api/v1/health" "后端 API" 60
      mode="local"
    elif [[ "$mode" == "local" ]]; then
      log_info "本地后端尚未运行，正在启动本地服务以完成数据库迁移与管理员初始化..."
      "$DEPLOY_DIR/scripts/local.sh" up --prod
    else
      die "未检测到运行中的后端服务。请指定 --mode docker 或 --mode local，或先执行 ./deploy.sh docker up / ./deploy.sh local up"
    fi
  fi

  local rc=0
  verify_admin --mode "$mode" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    log_ok "初始管理员初始化完成（登录用户名: ${BOOTSTRAP_ADMIN_USERNAME}，同时已自动生成 5 个默认智能体）。"
    return 0
  elif [[ "$rc" -eq 2 ]]; then
    log_warn "数据库已包含既有管理员账号，未进行覆盖。如需新增管理员，请使用既有管理员在 /admin/users 中创建。"
    return 0
  fi
  return "$rc"
}

create_admin() {
  local mode="auto"
  local new_user="" new_pass="" new_display=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode) mode="${2:-auto}"; shift 2 ;;
      --username) new_user="${2:-}"; shift 2 ;;
      --password) new_pass="${2:-}"; shift 2 ;;
      --display-name) new_display="${2:-}"; shift 2 ;;
      *) die "未知 create 选项: $1" ;;
    esac
  done

  [[ -n "$new_user" ]] || die "请指定 --username <用户名>"
  if [[ -z "$new_pass" ]]; then
    [[ -t 0 ]] || die "非交互模式请通过 --password <密码> 传入密码"
    read -rsp "请输入新管理员密码（12-72 位）: " new_pass
    printf '\n'
    read -rsp "再次确认新管理员密码: " new_pass2
    printf '\n'
    [[ "$new_pass" == "$new_pass2" ]] || die "两次输入的密码不一致"
  fi
  [[ -z "$new_display" ]] && new_display="$new_user"

  validate_admin_credentials "$new_user" "$new_pass" || die "新管理员用户名或密码不符合策略要求"

  load_env
  validate_admin_credentials "${BOOTSTRAP_ADMIN_USERNAME:-}" "${BOOTSTRAP_ADMIN_PASSWORD:-}" \
    || die "需要 deploy/.env 中有效的 BOOTSTRAP_ADMIN_* 凭证以调用管理员接口"

  resolve_endpoint "$mode" || die "未检测到运行中的后端 API，请先启动服务"

  local tmp_dir cookie_file body_file
  tmp_dir="$(mktemp -d)"
  chmod 700 "$tmp_dir"
  cookie_file="$tmp_dir/cookies.txt"
  body_file="$tmp_dir/body.json"
  trap 'rm -rf "'"$tmp_dir"'"' RETURN

  local op_user_json op_pass_json login_code
  op_user_json="$(printf '%s' "$BOOTSTRAP_ADMIN_USERNAME" | json_escape)"
  op_pass_json="$(printf '%s' "$BOOTSTRAP_ADMIN_PASSWORD" | json_escape)"
  login_code="$(printf '{"username":%s,"password":%s}' "$op_user_json" "$op_pass_json" | curl -sS --max-time 10 \
    -o "$body_file" -w '%{http_code}' \
    -c "$cookie_file" \
    -H 'Content-Type: application/json' \
    -H "Origin: ${API_ORIGIN}" \
    --data-binary @- \
    "${API_BASE}/api/v1/auth/login" || echo "000")"
  [[ "$login_code" == "200" ]] || die "使用 BOOTSTRAP_ADMIN_USERNAME='${BOOTSTRAP_ADMIN_USERNAME}' 登录失败 (HTTP ${login_code})"

  local csrf
  csrf="$(extract_csrf "$cookie_file")"
  [[ -n "$csrf" ]] || die "未能获取 CSRF 令牌"

  local nu_json nd_json np_json create_code
  nu_json="$(printf '%s' "$new_user" | json_escape)"
  nd_json="$(printf '%s' "$new_display" | json_escape)"
  np_json="$(printf '%s' "$new_pass" | json_escape)"

  create_code="$(printf '{"username":%s,"display_name":%s,"password":%s,"role":"admin"}' "$nu_json" "$nd_json" "$np_json" | curl -sS --max-time 10 \
    -o "$body_file" -w '%{http_code}' \
    -b "$cookie_file" \
    -H 'Content-Type: application/json' \
    -H "Origin: ${API_ORIGIN}" \
    -H "X-CSRF-Token: ${csrf}" \
    --data-binary @- \
    "${API_BASE}/api/v1/users" || echo "000")"

  curl -sS --max-time 5 -o /dev/null \
    -b "$cookie_file" \
    -H "Origin: ${API_ORIGIN}" \
    -H "X-CSRF-Token: ${csrf}" \
    -X POST "${API_BASE}/api/v1/auth/logout" || true

  if [[ "$create_code" == "201" ]]; then
    log_ok "已创建新管理员账号 '${new_user}'（自动分配 5 个默认智能体）。"
    return 0
  elif [[ "$create_code" == "409" ]]; then
    die "用户名 '${new_user}' 已存在 (HTTP 409)"
  else
    die "创建管理员失败 (HTTP ${create_code})"
  fi
}

CMD="${1:-help}"
shift || true

case "$CMD" in
  -h|--help|help)
    usage ;;
  init)
    init_admin "$@" ;;
  verify)
    verify_admin "$@" ;;
  create)
    create_admin "$@" ;;
  *)
    die "未知 admin 子命令: $CMD（使用 ./deploy.sh admin --help 查看用法）" ;;
esac
