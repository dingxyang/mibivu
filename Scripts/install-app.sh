#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
install_dir="${MIBIVU_INSTALL_DIR:-/Applications}"
launch=1
force_quit=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir)
      if [[ $# -lt 2 ]]; then
        echo "Missing argument for --dir" >&2
        exit 2
      fi
      install_dir="$2"
      shift 2
      ;;
    --no-launch)
      launch=0
      shift
      ;;
    --force)
      force_quit=1
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./Scripts/install-app.sh [--dir <path>] [--no-launch] [--force]

一键编译 release 版 Mibivu.app 并替换本地已安装的程序。
  --dir <path>  指定安装目录（默认 /Applications，也可用环境变量 MIBIVU_INSTALL_DIR）
  --no-launch   仅编译并替换，不自动启动
  --force       若正在运行的实例未能及时退出，则强制终止
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

output="${MIBIVU_OUTPUT_DIR:-$root/dist}"
built_app="$output/Mibivu.app"
target_app="${install_dir%/}/Mibivu.app"
target_exec="$target_app/Contents/MacOS/Mibivu"

"$root/Scripts/build-app.sh" release

mkdir -p "$install_dir"
if [[ ! -w "$install_dir" ]]; then
  echo "目标目录不可写：$install_dir" >&2
  echo "请使用 sudo 运行，或通过 --dir ~/Applications 安装到用户目录。" >&2
  exit 1
fi

is_target_running() {
  pgrep -f "^${target_exec}$" >/dev/null 2>&1
}

if is_target_running; then
  echo "检测到正在运行 $target_app，正在请求退出..."
  osascript -e 'tell application id "local.mibivu.recorder" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do
    if ! is_target_running; then
      break
    fi
    sleep 0.2
  done
  if is_target_running; then
    if [[ "$force_quit" == 1 ]]; then
      echo "优雅退出超时，正在强制结束进程..."
      pkill -9 -f "^${target_exec}$" 2>/dev/null || true
      sleep 0.3
    else
      echo "旧版本未能自动退出（可能正在等待保存录制），请先手动退出 Mibivu 后重试，或附加 --force。" >&2
      exit 1
    fi
  fi
fi

backup_app=""
if [[ -e "$target_app" ]]; then
  backup_app="${target_app}.mibivu-backup-$$"
  rm -rf "$backup_app"
  mv "$target_app" "$backup_app"
fi

if ! ditto "$built_app" "$target_app"; then
  echo "替换失败，正在恢复旧版本..." >&2
  rm -rf "$target_app"
  if [[ -n "$backup_app" && -e "$backup_app" ]]; then
    mv "$backup_app" "$target_app"
  fi
  exit 1
fi

if [[ -n "$backup_app" && -e "$backup_app" ]]; then
  rm -rf "$backup_app"
fi

echo "已替换安装：$target_app"

if [[ "$launch" == 1 ]]; then
  open "$target_app"
fi
