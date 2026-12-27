#!/usr/bin/env bash
# zram 升级到 97 分支（Nezuko 通用版，无 OEM 绑定）
# 用法: ./upgrade-zram-97.sh [-d 内核目录] [-y 写入] [--rollback] [-s]
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL="${KERNEL_DIR:-$PWD}"; WRITE=0; ROLLBACK=0; STATUS=0
FILES=(drivers/block/zram/zram_drv.c drivers/block/zram/zram_drv.h \
       drivers/block/zram/zcomp.c drivers/block/zram/zcomp.h \
       drivers/block/zram/zram_ioctl.c include/uapi/linux/zram_ioctl.h)
while [ $# -gt 0 ]; do case "$1" in
  -d) KERNEL="$2"; shift 2;;
  -y) WRITE=1; shift;;
  -s) STATUS=1; shift;;
  --rollback) ROLLBACK=1; shift;;
  *) echo "未知参数: $1"; exit 1;;
esac; done

cd "$KERNEL" 2>/dev/null || { echo "❌ 无法进入 $KERNEL"; exit 1; }
[ -f Makefile ] && [ -d drivers/block/zram ] || { echo "❌ 不是内核源码根目录"; exit 1; }

if [ "$STATUS" = 1 ]; then
  echo "=== 当前状态 ==="
  for f in "${FILES[@]}"; do printf "  %-38s %s 行\n" "$f" "$(wc -l < "$f" 2>/dev/null || echo 缺)"; done
  echo "--- 关键点 ---"
  printf "  zram_read_page(...,NULL) x %s (应为2)\n" "$(grep -c 'zram_read_page(zram, page, index, NULL)' drivers/block/zram/zram_drv.c)"
  printf "  end_bio 标签          x %s (应为1)\n" "$(grep -c '^end_bio:' drivers/block/zram/zram_drv.c)"
  printf "  kfree_rcu(wb_ctl)     x %s (应为1)\n" "$(grep -c 'kfree_rcu(wb_ctl, rcu)' drivers/block/zram/zram_drv.c)"
  printf "  UAPI VER1             x %s (应为1)\n" "$(grep -c 'PROCESS_PREFETCH_SIZE_VER1' include/uapi/linux/zram_ioctl.h)"
  exit 0
fi

if [ "$ROLLBACK" = 1 ]; then
  BK="$(ls -d .zram-backup/* 2>/dev/null | sort | tail -1)"
  [ -n "$BK" ] || { echo "❌ 没有备份可回滚"; exit 1; }
  for f in "${FILES[@]}"; do [ -f "$BK/$f" ] && cp -a "$BK/$f" "$f" && echo "还原 $f"; done
  echo "✅ 已回滚到 $BK"; exit 0
fi

echo "=== 预演（当前 → 目标）==="
ok=1
for f in "${FILES[@]}"; do
  cur=$(wc -l < "$f" 2>/dev/null || echo 0)
  if [ -f "$HERE/files/$f" ]; then printf "  %-38s %s → %s 行\n" "$f" "$cur" "$(wc -l < "$HERE/files/$f")"
  else echo "  ❌ 缺 files/$f"; ok=0; fi
done
[ $ok = 1 ] || exit 1
[ "$WRITE" = 1 ] || { echo; echo "预演结束。加 -y 写入。回滚: --rollback  查状态: -s"; exit 0; }

TS=$(date +%Y%m%d-%H%M%S); BK=".zram-backup/$TS"
echo "=== 写入（备份到 $BK）==="
for f in "${FILES[@]}"; do
  mkdir -p "$BK/$(dirname "$f")"; [ -f "$f" ] && cp -a "$f" "$BK/$f"
  mkdir -p "$(dirname "$f")"
  cp -a "$HERE/files/$f" "$f" && echo "✅ $f"
done

echo "=== 自检 ==="
fail=0
chk(){ if [ "$2" = "$3" ]; then echo "  ✅ $1 = $2"; else echo "  ❌ $1 = $2 (期望 $3)"; fail=1; fi; }
chk "zram_drv.c 行数" "$(wc -l < drivers/block/zram/zram_drv.c)" "3746"
chk "zram_read_page NULL" "$(grep -c 'zram_read_page(zram, page, index, NULL)' drivers/block/zram/zram_drv.c)" "2"
chk "zram_read_page bio 残留" "$(grep -c 'zram_read_page(zram, page, index, bio)' drivers/block/zram/zram_drv.c)" "0"
chk "end_bio 标签" "$(grep -c '^end_bio:' drivers/block/zram/zram_drv.c)" "1"
chk "kfree_rcu" "$(grep -c 'kfree_rcu(wb_ctl, rcu)' drivers/block/zram/zram_drv.c)" "1"
chk "prefetch_ctl 结构" "$(grep -c 'struct zram_prefetch_ctl {' drivers/block/zram/zram_drv.c)" "1"
chk "memzero_page" "$(grep -c 'memzero_page(page, size, PAGE_SIZE - size)' drivers/block/zram/zram_drv.c)" "1"
chk "UAPI VER1" "$(grep -c 'PROCESS_PREFETCH_SIZE_VER1' include/uapi/linux/zram_ioctl.h)" "1"
chk "ioctl 钩子" "$(grep -c '\.ioctl.*=.*zram_ioctl' drivers/block/zram/zram_drv.c)" "1"
chk "genhd.h 残留" "$(grep -c 'linux/genhd.h' drivers/block/zram/zram_drv.c)" "0"
chk "uaccess.h" "$(grep -c 'linux/uaccess.h' drivers/block/zram/zram_ioctl.c)" "1"
echo
[ $fail = 0 ] && echo "✅ 全部通过。可以编译了。" || echo "⚠️ 有项不通过，检查后再编。"
echo "回滚: ./upgrade-zram-97.sh --rollback"
