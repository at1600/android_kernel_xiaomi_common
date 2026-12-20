#!/bin/bash
# 顺序应用高通 overlay 补丁（-p1）
# 用法:
#   ./apply.sh                 默认应用 01~07 + 09（跳过 08 构建配置）
#   ./apply.sh --check         只预演，不落盘
#   ./apply.sh --with-build-config   连 08-build-config 一起
#   ./apply.sh --only 09-sched-walt,02-usb   只应用指定组
set -u
DIR="$(cd "$(dirname "$0")" && pwd)"
CHECK=0; WITHCFG=0; ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --check|-c) CHECK=1 ;;
    --with-build-config) WITHCFG=1 ;;
    --only) shift; ONLY="${1:-}" ;;
    *) echo "未知参数: $1"; exit 2 ;;
  esac
  shift
done

[ -d .git ] || { echo "❌ 请在 kernel 仓库根目录执行本脚本"; exit 1; }

if [ -n "$ONLY" ]; then
  LIST="$(echo "$ONLY" | tr ',' ' ')"
else
  LIST="01-soc-qcom 02-usb 03-pci 04-tty-spi-i2c 05-dma-dmabuf 06-firmware-rpmsg-virt 07-other-code 09-sched-walt"
  [ "$WITHCFG" = "1" ] && LIST="$LIST 08-build-config"
fi

ok=0; skip=0
for n in $LIST; do
  p="$DIR/patches/$n.patch"
  [ -f "$p" ] || { echo "⚠️  缺少 $n.patch，跳过"; skip=$((skip+1)); continue; }
  if git apply --check "$p" 2>/dev/null; then
    if [ "$CHECK" = "1" ]; then echo "OK    $n"; else git apply "$p" && echo "应用  $n"; fi
    ok=$((ok+1))
  else
    echo "跳过  $n（上下文不匹配，可能已应用或版本不同）"
    git apply --check "$p" 2>&1 | head -3 | sed 's/^/        /'
    skip=$((skip+1))
  fi
done

echo "----------------------------------------"
echo "完成: 成功 $ok 组，跳过 $skip 组"
[ "$CHECK" = "1" ] && echo "(预演模式，未修改任何文件)"
echo "回滚: ./revert.sh"
