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
  MIBIVU_ARCHIVE、MIBIVU_BUILD_DIR、MIBIVU_DISABLE_SWIFTPM_SANDBOX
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
  echo "新产物 Bundle ID 与项目配置不一致：期望 $project_bundle_id，实际 $built_bundle_id" >&2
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
    target_bundle_id="$(read_bundle_id "$target_app/Contents/Info.plist")"
    if [[ "$target_bundle_id" != "$bundle_id" ]]; then
      echo "拒绝替换 Bundle ID 不匹配的应用：$target_app（${target_bundle_id:-无法读取}）" >&2
      exit 1
    fi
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
      echo "跳过 Bundle ID 不匹配的应用：$candidate（${candidate_bundle_id:-无法读取}）" >&2
      continue
    fi
    candidates+=("$candidate")
  done

  if [[ ${#candidates[@]} -gt 1 ]]; then
    echo "发现多个已安装的 Mibivu，无法自动判断更新目标：" >&2
    printf '  %s\n' "${candidates[@]}" >&2
    echo "请通过 --dir <目录> 指定其中一个安装目录；构建产物已保留在 $built_app。" >&2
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

if [[ -z "$install_dir" ]]; then
  install_dir="$(dirname "$selected_app")"
fi

install_args=(--dir "$install_dir" --no-build)
if [[ "$launch" -eq 0 ]]; then
  install_args+=(--no-launch)
fi
if [[ "$force_quit" -eq 1 ]]; then
  install_args+=(--force)
fi

exec "$root/Scripts/install-app.sh" "${install_args[@]}"
