#!/usr/bin/env bash
# ============================================================
# 12.20 分支清理脚本 —— 删除混进仓库的分析产物与残留补丁碎片
#
# 用法：
#   bash 01-cleanup.sh            # 预演，只列出会删什么，不动文件
#   bash 01-cleanup.sh -y         # 真正执行删除
#   bash 01-cleanup.sh -y -k DIR  # 指定内核根目录（默认当前目录）
#
# 默认不删、不覆盖任何东西；全部删除项都是分析/调试产物，不参与编译。
# ============================================================
set -u

KROOT="."
APPLY=0

while [ $# -gt 0 ]; do
	case "$1" in
		-y|--yes) APPLY=1; shift ;;
		-k|--kernel) KROOT="$2"; shift 2 ;;
		-h|--help) sed -n '2,12p' "$0"; exit 0 ;;
		*) echo "未知参数: $1"; exit 2 ;;
	esac
done

cd "$KROOT" || { echo "进不去目录: $KROOT"; exit 1; }

# --- 安全检查：确认这是内核源码根，避免在错误目录里删东西 ---
if [ ! -f Makefile ] || [ ! -d kernel/sched ] || [ ! -d arch/arm64 ]; then
	echo "❌ 当前目录不像内核源码根（缺 Makefile / kernel/sched / arch/arm64）：$(pwd)"
	exit 1
fi
echo "内核根目录: $(pwd)"
[ "$APPLY" -eq 1 ] && echo "模式: 实际删除" || echo "模式: 预演（加 -y 才真删）"
echo

# --- 待删除清单 ---
# 说明：这些都是历次分析/打补丁留下的东西，git 里已有历史记录，删掉只是清工作树。
TARGETS=(
	# 根目录：上一轮分析产物被打包提交进来了
	"apply.sh"
	"install-fix.sh"
	"fix"
	"inventory.csv"
	"README-融合说明.txt"
	"walt-reference"
	# 手工跑 patch -p0 失败留下的乱码文件名（en-dash 而非连字符）
	"–p0"
	"–p0.rej"
	# 散落在驱动目录里的历史补丁碎片
	"drivers/dma/qcom/gpi_fix.diff"
	"drivers/regulator/fixed.diff"
	# 0 字节的配置碎片（内容为空，无任何作用）
	"arch/arm64/configs/haotian_perf.config"
	"arch/arm64/configs/haotian_consolidate.config"
)

FOUND=0
MISSING=0
TOTAL_KB=0
LIST=()
declare -A SEEN=()

for t in "${TARGETS[@]}"; do
	if [ -e "$t" ] || [ -L "$t" ]; then
		sz=$(du -sk -- "$t" 2>/dev/null | awk '{print $1}')
		[ -z "$sz" ] && sz=0
		TOTAL_KB=$((TOTAL_KB + sz))
		LIST+=("$t")
		SEEN["$t"]=1
		printf '  [待删] %-52s %6s KB\n' "$t" "$sz"
		FOUND=$((FOUND + 1))
	else
		printf '  [跳过] %-52s (不存在)\n' "$t"
		MISSING=$((MISSING + 1))
	fi
done

# --- 全树扫一遍残留的 .rej / .orig（patch 失败产物，一律不参与编译） ---
while IFS= read -r f; do
	[ -z "$f" ] && continue
	f="${f#./}"
	[ -n "${SEEN[$f]:-}" ] && continue
	SEEN["$f"]=1
	LIST+=("$f")
	printf '  [待删] %-52s %6s KB\n' "$f" "$(du -sk -- "$f" | awk '{print $1}')"
	FOUND=$((FOUND + 1))
done < <(find . -path ./.git -prune -o \( -name '*.rej' -o -name '*.orig' \) -print 2>/dev/null)

echo
echo "共 $FOUND 项待删，约 $((TOTAL_KB / 1024)) MB。"

if [ "$FOUND" -eq 0 ]; then
	echo "工作树已经是干净的，无需处理。"
	exit 0
fi

if [ "$APPLY" -ne 1 ]; then
	echo
	echo "以上为预演结果，未删除任何文件。确认无误后执行："
	echo "    bash $0 -y"
	exit 0
fi

echo
for t in "${LIST[@]}"; do
	rm -rf -- "$t" && echo "  已删除: $t"
done

echo
echo "✅ 清理完成。"
echo "   建议接着执行：git status --short | head -50   查看工作树变化"
