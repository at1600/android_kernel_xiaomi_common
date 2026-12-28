#!/usr/bin/env bash
# zram 默认算法内核修补：应用 / 预演 / 回滚
# 用法: ./apply.sh [-s 预演] [-y 应用] [--rollback]
set -euo pipefail
TREE="${KERNEL_TREE:-$HOME/android_kernel_xiaomi_common}"
HERE="$(cd "$(dirname "$0")" && pwd)"
P="$HERE/patches/zram-default-comp-fix.patch"
BK="$TREE/.zram-defcomp-backup"
Y=$'\e[33m'; G=$'\e[32m'; R=$'\e[31m'; N=$'\e[0m'
[ -f "$P" ] || { echo "${R}缺 $P${N}"; exit 1; }
cd "$TREE"

show(){ echo "${Y}--- 目标文件当前状态 ---${N}"
  grep -n 'default "lzo-rle"$\|default "unset-value"' drivers/block/zram/Kconfig || true
  grep -n 'CONFIG_ZRAM_DEF_COMP_LZORLE' arch/arm64/configs/gki_defconfig || echo "  (defconfig 未声明 ZRAM_DEF_COMP)"
  grep -n 'zcomp_available_algorithm(default_compressor)' drivers/block/zram/zram_drv.c || echo "  (zram_drv.c 无运行期兜底)"; }

case "${1:--s}" in
-s|--dry)
  echo "预演：只检查能否干净应用"
  if git apply --check "$P" 2>/dev/null; then
    echo "${G}可干净应用（当前是未打补丁状态）${N}"
  elif git apply --check -R "$P" 2>/dev/null; then
    echo "${Y}当前已经是打过补丁的状态，无需重复应用${N}"
  else
    echo "${R}既不能正向也不能反向应用 → 文件被别处改过，需手工核对${N}"; exit 1
  fi
  show ;;
-y|--apply)
  if git apply --check "$P" 2>/dev/null; then
    mkdir -p "$BK"; cp -a "$TREE"/{drivers/block/zram/Kconfig,drivers/block/zram/zram_drv.c,arch/arm64/configs/gki_defconfig} "$BK"/ 2>/dev/null || true
    git apply "$P"
    echo "${G}已应用${N}"
  elif git apply --check -R "$P" 2>/dev/null; then
    echo "${Y}已经是打过补丁的状态，跳过${N}"
  else
    echo "${R}既不能正向也不能反向应用，请手工核对${N}"; exit 1; fi
  show
  echo
  echo "${Y}重编：${N}make ARCH=arm64 ... （zram 相关 .o 会重编）"
  echo "回滚: $0 --rollback" ;;
--rollback)
  if git apply --check -R "$P" 2>/dev/null; then git apply -R "$P"; echo "${G}已回滚${N}"
  elif [ -d "$BK" ]; then cp -a "$BK"/Kconfig "$TREE/drivers/block/zram/"; cp -a "$BK"/zram_drv.c "$TREE/drivers/block/zram/"; cp -a "$BK"/gki_defconfig "$TREE/arch/arm64/configs/"; echo "${G}已用备份回滚${N}"
  else echo "${R}无法回滚${N}"; exit 1; fi
  show ;;
*) echo "用法: $0 [-s|-y|--rollback]"; exit 1 ;;
esac
