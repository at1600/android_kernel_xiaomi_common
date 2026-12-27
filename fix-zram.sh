#!/usr/bin/env bash
# 修复 zram：恢复被 211e684f("mi") 误删的 4 个文件
# 用法: ./fix-zram.sh [-d 内核目录] [-y 写入] [--rollback]
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
KERNEL="${KERNEL_DIR:-$PWD}"
WRITE=0
FILES=(drivers/block/zram/zram_drv.c drivers/block/zram/zram_drv.h \
       drivers/block/zram/zcomp.c drivers/block/zram/zcomp.h)

while [ $# -gt 0 ]; do case "$1" in
  -d) KERNEL="$2"; shift 2;;
  -y) WRITE=1; shift;;
  --rollback) ROLLBACK=1; shift;;
  *) echo "未知参数 $1"; exit 1;;
esac; done

cd "$KERNEL" || { echo "❌ 无法进入 $KERNEL"; exit 1; }
[ -f Makefile ] || { echo "❌ 不在内核源码根目录"; exit 1; }

if [ "${ROLLBACK:-0}" = "1" ]; then
  BK="$(ls -d .zram-backup/* 2>/dev/null | sort | tail -1)"
  [ -n "$BK" ] || { echo "❌ 没有备份"; exit 1; }
  for f in "${FILES[@]}"; do [ -f "$BK/$(basename $f)" ] && cp -a "$BK/$(basename $f)" "$f" && echo "还原 $f"; done
  echo "✅ 已回滚"; exit 0
fi

echo "=== 当前状态 ==="
for f in "${FILES[@]}"; do printf "  %-40s %s 行\n" "$f" "$(wc -l < "$f" 2>/dev/null || echo 0)"; done

echo "=== 预演 ==="
ok=1
for f in "${FILES[@]}"; do
  [ -f "$HERE/files/$f" ] && echo "  将写入 $f ($(wc -l < "$HERE/files/$f") 行)" || { echo "  ❌ 缺 files/$f"; ok=0; }
done
[ $ok = 1 ] || exit 1
[ $WRITE = 1 ] || { echo; echo "预演结束。加 -y 才写入。"; exit 0; }

TS=$(date +%Y%m%d-%H%M%S); BK=".zram-backup/$TS"
echo "=== 写入（备份到 $BK）==="
mkdir -p "$BK"
for f in "${FILES[@]}"; do
  [ -f "$f" ] && cp -a "$f" "$BK/"
  cp -a "$HERE/files/$f" "$f" && echo "✅ $f"
done

echo "=== 自检 ==="
echo -n "  zram_drv.c 行数: "; wc -l < drivers/block/zram/zram_drv.c
echo -n "  zram_ioctl 挂钩: "; grep -c 'zram_ioctl' drivers/block/zram/zram_drv.c
echo -n "  zcomp_create 定义: "; grep -c '^struct zcomp \*zcomp_create' drivers/block/zram/zcomp.c
echo -n "  genhd.h 残留(应为0): "; grep -c 'linux/genhd.h' drivers/block/zram/zram_drv.c || true
echo -n "  backend ops 结构: "; grep -c 'const struct zcomp_ops' drivers/block/zram/backend_*.c | awk -F: '{s+=$2} END{print s}'

GI=.gitignore
for p in '*.rej' '*.orig' '.zram-backup/' '.sakura-backup/'; do
  grep -qxF "$p" "$GI" 2>/dev/null || echo "$p" >> "$GI"
done
echo "✅ 已写入 .gitignore"
echo; echo "完成。回滚: ./fix-zram.sh --rollback"
