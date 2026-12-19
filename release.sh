#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
output="${MIBIVU_OUTPUT_DIR:-$root/dist}"
install_dir="${MIBIVU_INSTALL_DIR:-}"
launch=1
force_quit=0
allow_install=0
plist_buddy="/usr/libexec/PlistBuddy"

usage() {
  cat <<'EOF'
Usage: ./release.sh [--dir <path>] [--no-launch] [--force] [--install]

编译 release 版本并生成 dist/Mibivu.app。发现 Bundle ID 相同的已安装副本时，
先校验新产物，再安全替换并默认启动；没有已安装副本时只保留构建产物。

  --dir <path>  只更新指定目录中的 Mibivu.app（也可用 MIBIVU_INSTALL_DIR）
  --no-launch   更新后不自动启动
  --force       旧实例未能及时退出时强制结束
  --install     指定位置没有旧副本时仍允许全新安装；未指定目录时使用 /Applications
  -h, --help    显示帮助

构建相关环境变量（由 Scripts/build-app.sh 继承）：
  MIBIVU_OUTPUT_DIR、MIBIVU_UNIVERSAL、MIBIVU_VERSION、MIBIVU_BUILD、
  MIBIVU_ARCHIVE、MIBIVU_BUILD_DIR、MIBIVU_DISABLE_SWIFTPM_SANDBOX、
  MIBIVU_CODESIGN_IDENTITY
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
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
    --install)
      allow_install=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "$install_dir" in
  "~") install_dir="$HOME" ;;
  "~/"*) install_dir="$HOME/${install_dir:2}" ;;
esac
if [[ -n "$install_dir" && "$install_dir" != /* ]]; then
  install_dir="$PWD/$install_dir"
fi

read_bundle_id() {
  "$plist_buddy" -c 'Print :CFBundleIdentifier' "$1" 2>/dev/null || true
}

project_bundle_id="$(read_bundle_id "$root/Assets/Info.plist")"

# 正式构建入口会先完成签名校验，成功后才替换 dist 中的产物。
echo "正在构建 Mibivu release..."
"$root/Scripts/build-app.sh" release

built_app="$output/Mibivu.app"
built_info="$built_app/Contents/Info.plist"
if [[ ! -d "$built_app" || ! -f "$built_info" ]]; then
  echo "构建结束但未找到有效产物：$built_app" >&2
  exit 1
fi

built_bundle_id="$(read_bundle_id "$built_info")"
if [[ -z "$built_bundle_id" ]]; then
  echo "无法读取新产物的 CFBundleIdentifier，已停止替换。" >&2
  exit 1
fi
if [[ -n "$project_bundle_id" && "$built_bundle_id" != "$project_bundle_id" ]]; then
  echo "新产物 Bundle ID 与项目配置不一致：期望 ${project_bundle_id}，实际 ${built_bundle_id}" >&2
  exit 1
fi
bundle_id="$built_bundle_id"

built_executable="$("$plist_buddy" -c 'Print :CFBundleExecutable' "$built_info" 2>/dev/null || true)"
if [[ -z "$built_executable" || ! -x "$built_app/Contents/MacOS/$built_executable" ]]; then
  echo "新产物缺少可执行文件，已停止替换：$built_app" >&2
  exit 1
fi

selected_app=""
if [[ -n "$install_dir" ]]; then
  target_app="${install_dir%/}/Mibivu.app"
  if [[ -e "$target_app" || -L "$target_app" ]]; then
    selected_app="$target_app"
  elif [[ "$allow_install" == 1 ]]; then
    selected_app="$target_app"
  else
    echo "指定目录未发现已安装的同一应用，仅保留构建产物：$built_app"
    exit 0
  fi
else
  candidates=()
  for applications_dir in "/Applications" "$HOME/Applications"; do
    candidate="${applications_dir%/}/Mibivu.app"
    if [[ ! -d "$candidate" ]]; then
      continue
    fi
    candidate_bundle_id="$(read_bundle_id "$candidate/Contents/Info.plist")"
    if [[ "$candidate_bundle_id" != "$bundle_id" ]]; then
      echo "跳过 Bundle ID 不匹配的应用：${candidate}（${candidate_bundle_id:-无法读取}）" >&2
      continue
    fi
    candidates+=("$candidate")
  done

  if [[ ${#candidates[@]} -gt 1 ]]; then
    echo "发现多个已安装的 Mibivu，无法自动判断更新目标：" >&2
    printf '  %s\n' "${candidates[@]}" >&2
    echo "请通过 --dir <目录> 指定其中一个安装目录；构建产物已保留在 ${built_app}。" >&2
    exit 2
  elif [[ ${#candidates[@]} -eq 1 ]]; then
    selected_app="${candidates[0]}"
  elif [[ "$allow_install" == 1 ]]; then
    install_dir="/Applications"
    selected_app="/Applications/Mibivu.app"
  else
    echo "未发现已安装的同一应用，仅保留构建产物：$built_app"
    exit 0
  fi
fi

target_app="$selected_app"
install_dir="$(dirname "$target_app")"
running_executable="$built_executable"

if [[ -e "$target_app" || -L "$target_app" ]]; then
  target_bundle_id="$(read_bundle_id "$target_app/Contents/Info.plist")"
  if [[ "$target_bundle_id" != "$bundle_id" ]]; then
    echo "拒绝替换 Bundle ID 不匹配的应用：${target_app}（${target_bundle_id:-无法读取}）" >&2
    exit 1
  fi
  old_executable="$("$plist_buddy" -c 'Print :CFBundleExecutable' "$target_app/Contents/Info.plist" 2>/dev/null || true)"
  if [[ -n "$old_executable" ]]; then
    running_executable="$old_executable"
  fi
fi

if [[ "$built_app" -ef "$target_app" ]]; then
  echo "构建产物已经位于安装目录：$target_app"
  if [[ "$launch" -eq 1 ]]; then
    open "$target_app"
  fi
  exit 0
fi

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

target_exec="$target_app/Contents/MacOS/$running_executable"
is_target_running() {
  pgrep -f "^${target_exec}$" >/dev/null 2>&1
}

if is_target_running; then
  echo "检测到正在运行 ${target_app}，正在请求退出..."
  osascript -e "tell application id \"$bundle_id\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do
    if ! is_target_running; then
      break
    fi
    sleep 0.2
  done
  if is_target_running; then
    if [[ "$force_quit" -eq 1 ]]; then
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
installed_exec="$target_app/Contents/MacOS/$built_executable"
if [[ "$installed_bundle_id" != "$bundle_id" || ! -x "$installed_exec" ]]; then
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

if [[ "$launch" -eq 1 ]]; then
  open "$target_app"
fi
