#!/usr/bin/env bash
# MIUI zram 融合补丁 —— 应用/预演/自检/回滚
# 用法:
#   ./apply.sh            # 预演（不写入）
#   ./apply.sh -y         # 应用
#   ./apply.sh -s         # 只跑了自检
#   ./apply.sh --rollback # 回滚到最近一次备份
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TREE="${KERNEL_TREE:-$HOME/android_kernel_xiaomi_common}"
STAMP="$(date +%Y%m%d-%H%M%S)"
BK="$TREE/.miui-zram-backup/$STAMP"
FILES=(drivers/block/zram/zram_drv.c drivers/block/zram/zram_drv.h)

R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; N=$'\e[0m'
ok(){ echo "${G}✔${N} $*"; }
no(){ echo "${R}✘${N} $*"; FAIL=$((FAIL+1)); }
warn(){ echo "${Y}!${N} $*"; }

[ -d "$TREE/drivers/block/zram" ] || { echo "${R}✘ 找不到内核树: $TREE${N}"; exit 1; }

check(){
  FAIL=0
  local C="$TREE/drivers/block/zram/zram_drv.c" H="$TREE/drivers/block/zram/zram_drv.h"
  echo "── 自检 ($TREE) ──"

  grep -q 'ZRAM_COMPRESS_LOW,' "$H" && ok "h: ZRAM_COMPRESS_LOW 已入 enum" || no "h: 缺 ZRAM_COMPRESS_LOW"
  grep -q 'ZRAM_WB_IDLE_SHIFT	(__NR_ZRAM_PAGEFLAGS)' "$H" && ok "h: ZRAM_WB_IDLE_SHIFT 紧接 __NR_ZRAM_PAGEFLAGS" || no "h: ZRAM_WB_IDLE_SHIFT 异常"
  grep -q 'lowratio_pages' "$H" && ok "h: stats.lowratio_pages" || no "h: 缺 lowratio_pages"

  for f in zram_get_idle_count zram_set_idle_count zram_inc_idle_count zram_clear_idle_count; do
    grep -q "static inline.*$f" "$C" && ok "c: $f 定义" || no "c: $f 未定义"
  done

  grep -q 'zram_clear_idle_count(zram, index);' "$C" && ok "c: 读页清零计数" || no "c: 读页未清零计数"
  grep -q 'zram_inc_idle_count(zram, index);' "$C" && ok "c: mark_idle 累加计数" || no "c: mark_idle 未累加"

  grep -q 'static unsigned int glow_compress_ratio = 50;' "$C" && ok "c: glow_compress_ratio=50" || no "c: glow_compress_ratio 缺"
  grep -q 'zram_set_flag(zram, index, ZRAM_COMPRESS_LOW);' "$C" && ok "c: 写路径打 LOW 标记" || no "c: 写路径缺 LOW 标记"

  grep -q '&dev_attr_low_compress_ratio.attr,' "$C" && ok "c: low_compress_ratio 已注册" || no "c: low_compress_ratio 未注册"
  grep -q '&dev_attr_idle_stat.attr,' "$C" && ok "c: idle_stat 已注册" || no "c: idle_stat 未注册"
  grep -q '&dev_attr_new_stat.attr,' "$C" && ok "c: new_stat 已注册" || no "c: new_stat 未注册"

  local n; n=$(awk '/static ssize_t mm_stat_show/,/^}/' "$C" | grep -o '%8' | wc -l)
  [ "$n" -eq 10 ] && ok "c: mm_stat 输出 10 列" || no "c: mm_stat 列数=$n (应 10)"

  grep -q 'ZRAM_WB_IDLE_MAX >= (1U << ZRAM_WB_IDLE_BITS_LEN)' "$C" && ok "c: BUILD_BUG_ON 位宽保护" || no "c: 缺 BUILD_BUG_ON"

  python3 - "$C" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
t=re.sub(r'/\*.*?\*/','',s,flags=re.S); t=re.sub(r'//[^\n]*','',t)
t=re.sub(r'"(\\.|[^"\\])*"','""',t); t=re.sub(r"'(\\.|[^'\\])*'","''",t)
b,p,k=t.count('{')-t.count('}'),t.count('(')-t.count(')'),t.count('[')-t.count(']')
print("✔ 括号平衡" if (b,p,k)==(0,0,0) else f"✘ 括号不平衡 brace={b} paren={p} brack={k}")
sys.exit(0 if (b,p,k)==(0,0,0) else 1)
PY
  [ $? -ne 0 ] && FAIL=$((FAIL+1))

  echo
  if [ $FAIL -eq 0 ]; then echo "${G}全部通过（12 项）${N}"; else echo "${R}$FAIL 项失败${N}"; fi
  return $FAIL
}

case "${1:-}" in
  -s|--check) check; exit $? ;;
  --rollback)
    LAST=$(ls -1d "$TREE/.miui-zram-backup"/*/ 2>/dev/null | sort | tail -1)
    [ -n "$LAST" ] || { echo "${R}✘ 没有备份可回滚${N}"; exit 1; }
    for f in "${FILES[@]}"; do
      [ -f "$LAST/$f" ] && cp -av "$LAST/$f" "$TREE/$f"
    done
    echo "${G}已回滚到 $LAST${N}"; exit 0 ;;
  -y|--yes)
    mkdir -p "$BK/drivers/block/zram"
    for f in "${FILES[@]}"; do cp -av "$TREE/$f" "$BK/$f"; done
    echo "${G}备份 → $BK${N}"
    for f in "${FILES[@]}"; do
      cp -v "$HERE/files/$f" "$TREE/$f"
    done
    echo; check ;;
  *)
    echo "${Y}预演模式（不写入）${N}"
    for f in "${FILES[@]}"; do
      echo "── $f ──"
      diff -u "$TREE/$f" "$HERE/files/$f" | head -40 || true
      echo
    done
    echo "确认无误后执行: ./apply.sh -y"
    echo "应用后自检:     ./apply.sh -s"
    echo "回滚:           ./apply.sh --rollback"
    ;;
esac
