#!/bin/sh
set -eu
# 只在 Mac 宿主机运行。隔离用户 Python 路径，使用 Xcode 命令行工具提供的标准库。
exec /usr/bin/python3 -I "$(dirname "$0")/build_plugin.py"
