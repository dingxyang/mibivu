#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
foreground=0
configuration="debug"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fg|--foreground)
      foreground=1
      shift
      ;;
    --release)
      configuration="release"
      shift
      ;;
    --debug)
      configuration="debug"
      shift
      ;;
    -h|--help)
      cat <<'EOF'
Usage: ./Scripts/dev.sh [--debug|--release] [--fg]

本地一键构建并启动 Mibivu 用于开发调试。
  --debug      使用 debug 配置快速增量构建（默认）
  --release    使用 release 配置构建
  --fg         在前台运行可执行文件，便于在终端查看日志并 Ctrl+C 退出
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
app="$output/Mibivu.app"
executable="$app/Contents/MacOS/Mibivu"

# 仅关闭此前由同一开发路径启动的实例，不影响 /Applications 中已安装的版本
pids="$(pgrep -f "^${executable}$" || true)"
if [[ -n "$pids" ]]; then
  echo "正在关闭旧的开发调试实例..."
  kill $pids 2>/dev/null || true
  for _ in $(seq 1 30); do
    if ! pgrep -f "^${executable}$" >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
fi

"$root/Scripts/build-app.sh" "$configuration"

if [[ "$foreground" == 1 ]]; then
  echo "在前台启动 $executable（按 Ctrl+C 退出）"
  exec "$executable"
else
  echo "启动 $app"
  open -n "$app"
fi
