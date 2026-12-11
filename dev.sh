#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# 保留现有开发入口的参数、行为和退出状态。
exec "$root/Scripts/dev.sh" "$@"
