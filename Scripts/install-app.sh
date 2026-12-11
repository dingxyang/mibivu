#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
install_dir="${MIBIVU_INSTALL_DIR:-/Applications}"
launch=1
force_quit=0
build_first=1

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
    --no-build)
      build_first=0
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./Scripts/install-app.sh [--dir <path>] [--no-launch] [--force] [--no-build]

一键编译 release 版 Mibivu.app 并替换本地已安装的程序。
  --dir <path>  指定安装目录（默认 /Applications，也可用环境变量 MIBIVU_INSTALL_DIR）
  --no-launch   仅编译并替换，不自动启动
  --force       若正在运行的实例未能及时退出，则强制终止
  --no-build    直接使用 MIBIVU_OUTPUT_DIR（默认 dist）中已构建并校验的 Mibivu.app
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
plist_buddy="/usr/libexec/PlistBuddy"

read_bundle_id() {
  "$plist_buddy" -c 'Print :CFBundleIdentifier' "$1" 2>/dev/null || true
}

if [[ "$build_first" -eq 1 ]]; then
  "$root/Scripts/build-app.sh" release
fi

built_info="$built_app/Contents/Info.plist"
expected_bundle_id="$(read_bundle_id "$built_info")"
built_executable="$("$plist_buddy" -c 'Print :CFBundleExecutable' "$built_info" 2>/dev/null || true)"
if [[ ! -d "$built_app" || -z "$expected_bundle_id" || -z "$built_executable" || ! -x "$built_app/Contents/MacOS/$built_executable" ]]; then
  echo "构建产物不存在或不完整，已停止安装：$built_app" >&2
  exit 1
fi

target_app="${install_dir%/}/Mibivu.app"
target_executable="$built_executable"
if [[ -e "$target_app" || -L "$target_app" ]]; then
  target_bundle_id="$(read_bundle_id "$target_app/Contents/Info.plist")"
  if [[ "$target_bundle_id" != "$expected_bundle_id" ]]; then
    echo "拒绝替换 Bundle ID 不匹配的应用：$target_app（${target_bundle_id:-无法读取}）" >&2
    exit 1
  fi
  old_executable="$("$plist_buddy" -c 'Print :CFBundleExecutable' "$target_app/Contents/Info.plist" 2>/dev/null || true)"
  if [[ -n "$old_executable" ]]; then
    target_executable="$old_executable"
  fi
fi
target_exec="$target_app/Contents/MacOS/$target_executable"

if ! mkdir -p "$install_dir"; then
  echo "无法创建目标目录：$install_dir" >&2
  echo "请检查权限，或通过 --dir ~/Applications 安装到用户目录。" >&2
  exit 1
fi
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
  osascript -e "tell application id \"$expected_bundle_id\" to quit" >/dev/null 2>&1 || true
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
if [[ -e "$target_app" || -L "$target_app" ]]; then
  backup_app="${target_app}.mibivu-backup-$$"
  if [[ -e "$backup_app" || -L "$backup_app" ]]; then
    echo "备份路径已存在，停止替换：$backup_app" >&2
    exit 1
  fi
  if ! mv "$target_app" "$backup_app"; then
    echo "无法移走旧版本，原应用仍保留在 $target_app" >&2
    exit 1
  fi
fi

restore_old_app() {
  rm -rf "$target_app" 2>/dev/null || true
  if [[ -z "$backup_app" || ! -e "$backup_app" ]]; then
    return 0
  fi
  if mv "$backup_app" "$target_app"; then
    echo "已恢复旧版本：$target_app" >&2
  else
    echo "自动恢复失败；旧版本仍完整保留在 $backup_app" >&2
  fi
}

if ! ditto "$built_app" "$target_app"; then
  echo "复制新产物失败，正在恢复旧版本..." >&2
  restore_old_app
  exit 1
fi

installed_bundle_id="$(read_bundle_id "$target_app/Contents/Info.plist")"
if [[ "$installed_bundle_id" != "$expected_bundle_id" || ! -x "$target_exec" ]]; then
  echo "新安装副本校验失败，正在恢复旧版本..." >&2
  restore_old_app
  exit 1
fi

if [[ -n "$backup_app" && -e "$backup_app" ]]; then
  if ! rm -rf "$backup_app"; then
    echo "新版本已安装，但旧版本备份未能删除：$backup_app" >&2
  fi
fi

echo "已替换安装：$target_app"

if [[ "$launch" == 1 ]]; then
  open "$target_app"
fi
