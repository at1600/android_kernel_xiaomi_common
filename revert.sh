#!/bin/bash
# 反向回滚（按应用顺序的逆序）
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
[ -d .git ] || { echo "❌ 请在 kernel 仓库根目录执行本脚本"; exit 1; }
LIST="08-build-config 09-sched-walt 07-other-code 06-firmware-rpmsg-virt 05-dma-dmabuf 04-tty-spi-i2c 03-pci 02-usb 01-soc-qcom"
for n in $LIST; do
  p="$DIR/patches/$n.patch"
  [ -f "$p" ] || continue
  if git apply -R --check "$p" 2>/dev/null; then
    git apply -R "$p" && echo "回滚  $n"
  else
    echo "跳过  $n（未应用或不匹配）"
  fi
done
echo "----------------------------------------"
echo "如需彻底还原: git checkout -- . && git clean -fd <仅在你确认无未跟踪文件时>"
