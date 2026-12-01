#!/usr/bin/env bash
# Download and verify the pinned official DingTalk Workspace CLI (dws v1.0.65).
# Tries official GitHub Release first, then falls back to official npm tarball
# (npmmirror / npmjs), enforcing the exact pinned SHA-256 on both archive and binary.

set -euo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

DWS_VERSION="1.0.65"
DWS_SHA_TAR_AMD64="e712e01924935070ef0d313ef898bf90e5124c6c4ad9ef197c3647180b4be9cb"
DWS_SHA_BIN_AMD64="81c402bc02cafe3d7e145469758dbd0af69948f393da30dcc5a0f970d250c7ae"
DWS_SHA_TAR_ARM64="8858dbaaa9552c4028aaa23c621d4ab960e1eda8d5078e238e7ec216ac2a00d7"
DWS_SHA_BIN_ARM64="a03d996368cfa5ed99d9e1d96394879db1d90d384b2983e59a23bdc3cf3b0126"

usage() {
  cat <<'EOF'
用法: ./deploy.sh dws <命令> [选项]

命令:
  install [--dest <目录>] [--write-env] [--no-write-env] [--source auto|github|npm]
                          下载固定版本官方 dws v1.0.65，严格校验压缩包与二进制 SHA-256
  status                  检查当前配置的 DWS 二进制是否存在、可执行及 SHA-256 是否匹配
EOF
}

detect_linux_arch() {
  local os arch
  os="$(uname -s)"
  [[ "$os" == "Linux" ]] || die "后端 DWS 模块仅支持 Linux（当前系统: $os）"
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64)
      DWS_ARCH="amd64"
      EXPECTED_TAR_SHA="$DWS_SHA_TAR_AMD64"
      EXPECTED_BIN_SHA="$DWS_SHA_BIN_AMD64"
      ;;
    aarch64|arm64)
      DWS_ARCH="arm64"
      EXPECTED_TAR_SHA="$DWS_SHA_TAR_ARM64"
      EXPECTED_BIN_SHA="$DWS_SHA_BIN_ARM64"
      ;;
    *)
      die "不支持的 CPU 架构: $arch（仅支持 amd64 / arm64）" ;;
  esac
}

file_sha256() {
  sha256sum "$1" | awk '{print $1}'
}

upsert_env_key() {
  local file="$1" key="$2" val="$3"
  local tmp
  tmp="$(mktemp)"
  chmod 600 "$tmp"
  if grep -q "^${key}=" "$file" 2>/dev/null; then
    awk -v k="$key" -v v="$val" 'BEGIN{FS=OFS="="} $1==k{$0=k"="v} {print}' "$file" > "$tmp"
  else
    cat "$file" > "$tmp"
    printf '%s=%s\n' "$key" "$val" >> "$tmp"
  fi
  mv "$tmp" "$file"
  chmod 600 "$file"
}

download_tarball() {
  local out_tar="$1"
  local source_mode="$2"
  local tar_name="dws-linux-${DWS_ARCH}.tar.gz"
  local gh_url="https://github.com/DingTalk-Real-AI/dingtalk-workspace-cli/releases/download/v${DWS_VERSION}/${tar_name}"
  local npm_primary="${NPM_REGISTRY:-https://registry.npmmirror.com}"
  npm_primary="${npm_primary%/}"
  local npm_urls=(
    "${npm_primary}/dingtalk-workspace-cli/-/dingtalk-workspace-cli-${DWS_VERSION}.tgz"
    "https://registry.npmjs.org/dingtalk-workspace-cli/-/dingtalk-workspace-cli-${DWS_VERSION}.tgz"
  )

  if [[ "$source_mode" == "auto" || "$source_mode" == "github" ]]; then
    log_info "尝试从 GitHub Releases 下载 dws v${DWS_VERSION} (${DWS_ARCH})..."
    if curl -fsSL --connect-timeout 10 --max-time 180 -o "$out_tar" "$gh_url" 2>/dev/null; then
      if [[ "$(file_sha256 "$out_tar")" == "$EXPECTED_TAR_SHA" ]]; then
        log_ok "GitHub Releases 下载并校验压缩包 SHA-256 通过"
        return 0
      fi
      log_warn "GitHub 下载的压缩包校验不匹配，尝试回退官方 npm 包源..."
      rm -f "$out_tar"
    elif [[ "$source_mode" == "github" ]]; then
      die "从 GitHub Releases 下载失败: $gh_url"
    else
      log_warn "GitHub Releases 连接失败或超时，自动回退官方 npm 包源..."
    fi
  fi

  local tmp_pkg
  tmp_pkg="$(mktemp)"
  trap 'rm -f "'"$tmp_pkg"'"' RETURN

  local url
  for url in "${npm_urls[@]}"; do
    log_info "尝试从 npm 镜像下载 dingtalk-workspace-cli@${DWS_VERSION} ($url)..."
    if curl -fsSL --connect-timeout 15 --max-time 240 -o "$tmp_pkg" "$url" 2>/dev/null; then
      if tar -xzOf "$tmp_pkg" "package/assets/${tar_name}" > "$out_tar" 2>/dev/null; then
        if [[ "$(file_sha256 "$out_tar")" == "$EXPECTED_TAR_SHA" ]]; then
          log_ok "已从官方 npm 包提取 ${tar_name} 并校验 SHA-256 通过"
          return 0
        fi
        log_warn "提取出的 ${tar_name} SHA-256 校验失败，尝试下一个镜像..."
      fi
    fi
    rm -f "$tmp_pkg" "$out_tar"
  done

  die "无法下载固定版本 dws v${DWS_VERSION}（所有官方源均失败）。可检查网络或在 deploy/.env 中配置 NPM_REGISTRY / 手动指定 DWS_BINARY。"
}

install_dws() {
  local dest_dir="$RUN_DIR/dws/v${DWS_VERSION}"
  local write_env="auto"
  local source_mode="auto"

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dest) dest_dir="${2:-}"; shift 2 ;;
      --write-env) write_env="yes"; shift ;;
      --no-write-env) write_env="no"; shift ;;
      --source) source_mode="${2:-auto}"; shift 2 ;;
      *) die "未知 install 选项: $1" ;;
    esac
  done

  if [[ -f "$ENV_FILE" ]]; then
    load_env
  fi

  detect_linux_arch
  mkdir -p "$dest_dir"
  local bin_path="$dest_dir/dws"

  if [[ -x "$bin_path" && "$(file_sha256 "$bin_path")" == "$EXPECTED_BIN_SHA" ]]; then
    log_ok "已存在校验通过的 dws v${DWS_VERSION}: $bin_path"
  else
    local tmp_dir tmp_tar
    tmp_dir="$(mktemp -d)"
    tmp_tar="$tmp_dir/dws.tar.gz"
    trap 'rm -rf "'"$tmp_dir"'"' RETURN

    download_tarball "$tmp_tar" "$source_mode"

    tar -xzf "$tmp_tar" -C "$tmp_dir"
    local extracted=""
    if [[ -f "$tmp_dir/dws" ]]; then
      extracted="$tmp_dir/dws"
    else
      extracted="$(find "$tmp_dir" -maxdepth 2 -type f -name dws | head -n 1)"
    fi
    [[ -n "$extracted" && -f "$extracted" ]] || die "压缩包内未找到 dws 可执行文件"

    local actual_bin_sha
    actual_bin_sha="$(file_sha256 "$extracted")"
    if [[ "$actual_bin_sha" != "$EXPECTED_BIN_SHA" ]]; then
      die "提取的 dws 二进制 SHA-256 不匹配（期望 $EXPECTED_BIN_SHA，实际 $actual_bin_sha）"
    fi

    install -m 0755 "$extracted" "$bin_path"
    log_ok "dws v${DWS_VERSION} 已安装并校验通过: $bin_path"
  fi

  if [[ "$write_env" == "yes" || ( "$write_env" == "auto" && -f "$ENV_FILE" ) ]]; then
    require_env_file
    upsert_env_key "$ENV_FILE" "DWS_BINARY" "$bin_path"
    upsert_env_key "$ENV_FILE" "DWS_HOST_BINARY" "$bin_path"
    upsert_env_key "$ENV_FILE" "DWS_BINARY_SHA256" "$EXPECTED_BIN_SHA"
    log_ok "已将 DWS_BINARY / DWS_HOST_BINARY / DWS_BINARY_SHA256 写入 $ENV_FILE"
  fi
}

status_dws() {
  if [[ -f "$ENV_FILE" ]]; then
    load_env
  fi
  local target="${DWS_BINARY:-${DWS_HOST_BINARY:-}}"
  if [[ -z "$target" ]]; then
    log_warn "deploy/.env 中尚未配置 DWS_BINARY（可运行 ./deploy.sh dws install 自动下载 v${DWS_VERSION}）"
    return 0
  fi
  if [[ ! -x "$target" ]]; then
    die "配置的 DWS 二进制不存在或不可执行: $target"
  fi
  local sha
  sha="$(file_sha256 "$target")"
  log_ok "DWS 二进制: $target"
  if [[ -n "${DWS_BINARY_SHA256:-}" ]]; then
    if [[ "$sha" == "${DWS_BINARY_SHA256}" ]]; then
      log_ok "SHA-256 校验通过: $sha"
    else
      die "SHA-256 不匹配（.env=${DWS_BINARY_SHA256}, 实际=${sha}）"
    fi
  else
    log_warn "deploy/.env 中未配置 DWS_BINARY_SHA256（实际 SHA-256: $sha）"
  fi
}

CMD="${1:-help}"
shift || true

case "$CMD" in
  -h|--help|help)
    usage ;;
  install|download)
    install_dws "$@" ;;
  status)
    status_dws ;;
  *)
    die "未知 dws 子命令: $CMD（使用 ./deploy.sh dws --help 查看用法）" ;;
esac
