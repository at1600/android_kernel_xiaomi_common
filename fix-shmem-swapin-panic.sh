#!/usr/bin/env bash
# ============================================================================
#  一键修复：shmem_swapin_folio() 中 folio_put(NULL) 导致的空指针 panic
#
#  症状（pandora / 6.12.69-android16-5-ga8f88ad96df3）：
#    Unable to handle kernel NULL pointer dereference at virtual address 0000000000000034
#    pc : shmem_swapin_folio+0x494/0x810
#    Call trace: shmem_swapin_folio -> shmem_get_folio_gfp -> shmem_fault
#                -> __do_fault -> do_pte_missing -> handle_mm_fault
#
#  根因：mm/shmem.c 的 shmem_swapin_folio() 里，`if (!folio)` 分支内多出了
#        folio_put(folio); folio = NULL;  两行（folio 此时必为 NULL），
#        folio_put(NULL) -> put_page_testzero(NULL) ->
#        atomic_dec_and_test(&((struct page *)0)->_refcount) ->
#        访问 0x34 地址（.= struct page._refcount 偏移）-> panic。
#
#  该分支在 shmem_split_large_entry() 返回 -EEXIST / -ENOMEM 时进入：
#        -EEXIST  = 多线程同时 fault 同一个已换出的 tmpfs/memfd 页（非常常见）
#        -ENOMEM  = 内存紧张时 xas 分裂分配失败
#  所以表现是“偶发卡死重启”，且同一次开机里可多次复现。
#
#  用法：
#    ./fix-shmem-swapin-panic.sh                 # 自动找内核树并修复
#    ./fix-shmem-swapin-panic.sh /path/to/tree   # 指定内核树
#    ./fix-shmem-swapin-panic.sh --check         # 只检查，不改
#    ./fix-shmem-swapin-panic.sh -R              # 回滚（把两行加回去）
#
#  幂等：已修好的树再跑只会提示“已修复”，不会重复改。
#  安全：改前自动备份为 mm/shmem.c.before-swapinfix-<时间戳>
# ============================================================================
set -euo pipefail

REVERT=0
CHECKONLY=0
TREE=""

while [ $# -gt 0 ]; do
	case "$1" in
		-R|--revert) REVERT=1 ;;
		-c|--check)  CHECKONLY=1 ;;
		-h|--help)   sed -n '1,40p' "$0"; exit 0 ;;
		-*)          echo "未知参数: $1"; exit 2 ;;
		*)           TREE="$1" ;;
	esac
	shift
done

say()  { printf '%s\n' "$*"; }
ok()   { printf '  [OK]   %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }
die()  { printf '  [FAIL] %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 找内核树 --
detect_tree() {
	local d
	# 1) 显式传入
	if [ -n "$TREE" ]; then
		[ -f "$TREE/mm/shmem.c" ] || die "指定路径下没有 mm/shmem.c: $TREE"
		echo "$TREE"; return
	fi
	# 2) 当前目录向上找（最多 4 层）
	d="$(pwd)"
	for _ in 1 2 3 4; do
		if [ -f "$d/mm/shmem.c" ] && [ -f "$d/Makefile" ]; then echo "$d"; return; fi
		d="$(dirname "$d")"
	done
	# 3) 常见位置
	for d in \
		"$HOME/android_kernel_xiaomi_common" \
		"$HOME/kernel/android_kernel_xiaomi_common" \
		"$HOME/kernel" \
		"$HOME/linux" \
		"/opt/android_kernel_xiaomi_common" \
		"$HOME/../android_kernel_xiaomi_common"
	do
		if [ -f "$d/mm/shmem.c" ] && [ -f "$d/Makefile" ]; then echo "$d"; return; fi
	done
	# 4) 从 HOME 浅层搜索
	d="$(find "$HOME" -maxdepth 3 -name shmem.c -path '*/mm/shmem.c' -print -quit 2>/dev/null | sed 's#/mm/shmem.c$##')"
	if [ -n "$d" ]; then echo "$d"; return; fi
	die "没找到内核树，请显式传路径： $0 /path/to/android_kernel_xiaomi_common"
}

TREE="$(detect_tree)"
SHMEM="$TREE/mm/shmem.c"
say "内核树: $TREE"

# 版本校验（不阻断，只提示）
if grep -q '^PATCHLEVEL = ' "$TREE/Makefile" 2>/dev/null; then
	KL="$(awk -F'= ' '/^VERSION = /{v=$2} /^PATCHLEVEL = /{p=$2} /^SUBLEVEL = /{s=$2} END{print v"."p"."s}' "$TREE/Makefile")"
	[ "$KL" = "6.12.69" ] && ok "内核版本 $KL（与崩溃日志一致）" || warn "内核版本 $KL，日志是 6.12.69；补丁按 6.12.69 上下文写的，请确认这段代码还在"
fi

# ------------------------------------------------------------- 定位问题块 --
BAD_SEQ1='if (split_order < 0) {'
BAD_SEQ2='folio_put(folio);'
BAD_SEQ3='folio = NULL;'
BAD_SEQ4='error = split_order;'

has_bug() {
	# 精确匹配四行连续出现（含 tab 缩进）
	python3 - "$SHMEM" <<'PYEOF'
import sys
t=open(sys.argv[1],encoding='utf-8',errors='surrogateescape').read()
bad="\t\tif (split_order < 0) {\n\t\t\tfolio_put(folio);\n\t\t\tfolio = NULL;\n\t\t\terror = split_order;\n"
print("BUG" if t.count(bad)==1 else ("NOBUG" if t.count(bad)==0 else "AMBIG"))
PYEOF
}

has_fix() {
	python3 - "$SHMEM" <<'PYEOF'
import sys
t=open(sys.argv[1],encoding='utf-8',errors='surrogateescape').read()
good="\t\tif (split_order < 0) {\n\t\t\terror = split_order;\n"
bad ="if (split_order < 0) {\n\t\t\tfolio_put(folio);"
print("FIXED" if (t.count(good)>=1 and bad not in t) else "NOTFIXED")
PYEOF
}

STATE="$(has_bug)"
say "扫描结果: $STATE"

case "$STATE" in
	BUG) : ;;
	AMBIG) die "这段代码出现了多次（可能是别的分支），请人工确认，脚本不动手。" ;;
	NOBUG)
		if [ "$(has_fix)" = "FIXED" ]; then
			ok "已经是修复后的状态，无需再改。"
			[ "$REVERT" = "1" ] || exit 0
		else
			die "没找到预期的代码块，可能内核树版本不对（本补丁针对 6.12.69 ACK 的 mm/shmem.c）。"
		fi
		;;
esac

if [ "$CHECKONLY" = "1" ]; then
	say ""
	say "上下文（人工确认用）："
	grep -n -A8 -B4 'shmem_split_large_entry(inode, index, swap, gfp)' "$SHMEM" | head -40 || true
	exit 0
fi

# ------------------------------------------------------------------ 备份 --
TS="$(date +%Y%m%d-%H%M%S)"
BAK="$SHMEM.before-swapinfix-$TS"
cp -p "$SHMEM" "$BAK"
ok "已备份: $BAK"

# ------------------------------------------------------------------ 修改 --
python3 - "$SHMEM" "$REVERT" <<'PYEOF'
import io,sys
path=sys.argv[1]; revert=(sys.argv[2]=="1")
t=open(path,encoding='utf-8',errors='surrogateescape').read()

bad="\t\tif (split_order < 0) {\n\t\t\tfolio_put(folio);\n\t\t\tfolio = NULL;\n\t\t\terror = split_order;\n"
good="\t\tif (split_order < 0) {\n\t\t\terror = split_order;\n"

if not revert:
    assert t.count(bad)==1, "问题块不唯一/不存在，已中止"
    t=t.replace(bad,good,1)
else:
    assert t.count(good)>=1, "找不到可回滚的位置"
    # 只回滚 shmem_swapin_folio 里的那一处：用其前文唯一标识
    anchor="""		/* Or update major stats only when swapin succeeds?? */
		if (fault_type) {
			*fault_type |= VM_FAULT_MAJOR;
			count_vm_event(PGMAJFAULT);
			count_memcg_event_mm(fault_mm, PGMAJFAULT);
		}
"""
    i=t.find(anchor)
    assert i>0, "定位失败，无法安全回滚"
    j=t.find(good,i)
    assert j>0 and j-i<1200, "定位失败，无法安全回滚"
    t=t[:j]+bad+t[j+len(good):]

open(path,'w',encoding='utf-8',errors='surrogateescape').write(t)
print("WROTE")
PYEOF
ok "mm/shmem.c 已更新"

# ------------------------------------------------------------------ 校验 --
python3 - "$SHMEM" <<'PYEOF'
import sys
t=open(sys.argv[1],encoding='utf-8',errors='surrogateescape').read()
bad="\t\t\tfolio_put(folio);\n\t\t\tfolio = NULL;\n\t\t\terror = split_order;"
print("残留问题块!" if bad in t else "校验通过：问题块已不存在")
i=t.find("static int shmem_swapin_folio(struct inode *inode, pgoff_t index,")
i=t.find("static int shmem_swapin_folio(struct inode *inode, pgoff_t index,", i+1)
seg=t[i:i+3200]
k=seg.find("shmem_split_large_entry")
print("---- shmem_swapin_folio 相关片段 ----")
print(seg[max(0,k-260):k+240])
PYEOF

say ""
if [ "$REVERT" = "0" ]; then
	say "完成。下一步："
	say "  1) 编译（用你惯用的 kleaf 命令，变体用 perf，别用 consolidate）："
	say "       tools/bazel build //common:kernel_aarch64_dist --config=fast   # 或你的 build-perf.sh"
	say "  2) 刷入 boot，重启后跑："
	say "       dmesg | grep -i 'shmem_swapin_folio'      # 应该再无输出"
	say "  3) 想回滚： $0 $TREE -R"
else
	say "已回滚，mm/shmem.c 恢复为修复前状态（备份仍在 $BAK）。"
fi

