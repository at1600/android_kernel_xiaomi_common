#!/usr/bin/env bash
# ============================================================
# 12.20 分支替换文件铺设脚本
#
# 用法：
#   bash 02-apply-fix.sh             # 预演：只做 diff 对比，不写文件
#   bash 02-apply-fix.sh -y          # 真正覆盖
#   bash 02-apply-fix.sh -y -k DIR   # 指定内核根目录（默认当前目录）
#
# 行为：
#   - fix/ 下按相对路径存放替换文件，脚本照原路径铺回内核树
#   - 覆盖前把原文件备份成 <文件名>.bak.<时间戳>
#   - 目标不存在的新文件会自动建目录
#   - 预演模式只打印 diff，不改任何东西
# ============================================================
set -u

KROOT="."
APPLY=0
HERE="$(cd "$(dirname "$0")" && pwd)"
FIXDIR="$HERE/fix"

while [ $# -gt 0 ]; do
	case "$1" in
		-y|--yes) APPLY=1; shift ;;
		-k|--kernel) KROOT="$2"; shift 2 ;;
		-h|--help) sed -n '2,15p' "$0"; exit 0 ;;
		*) echo "未知参数: $1"; exit 2 ;;
	esac
done

cd "$KROOT" || { echo "进不去目录: $KROOT"; exit 1; }
if [ ! -f Makefile ] || [ ! -d kernel/sched ] || [ ! -d arch/arm64 ]; then
	echo "❌ 当前目录不像内核源码根：$(pwd)"
	exit 1
fi
[ -d "$FIXDIR" ] || { echo "❌ 找不到 fix/ 目录：$FIXDIR"; exit 1; }

STAMP="$(date +%Y%m%d-%H%M%S)"
echo "内核根目录: $(pwd)"
[ "$APPLY" -eq 1 ] && echo "模式: 实际写入" || echo "模式: 预演（加 -y 才写）"
echo

N=0
while IFS= read -r rel; do
	rel="${rel#./}"
	src="$FIXDIR/$rel"
	dst="./$rel"
	N=$((N + 1))
	echo "── $rel"

	if [ ! -e "$dst" ]; then
		echo "   状态: 新文件（原树里没有）"
		if [ "$APPLY" -eq 1 ]; then
			mkdir -p "$(dirname "$dst")"
			cp -a "$src" "$dst"
			echo "   已写入"
		fi
		echo
		continue
	fi

	if cmp -s "$src" "$dst"; then
		echo "   状态: 已一致，无需改动"
		echo
		continue
	fi

	echo "   状态: 内容不同，差异如下（左=原文件 右=替换文件）"
	diff -u "$dst" "$src" | sed -n '3,40p' | sed 's/^/     /'

	if [ "$APPLY" -eq 1 ]; then
		cp -a "$dst" "$dst.bak.$STAMP"
		cp -a "$src" "$dst"
		echo "   已覆盖，原件备份为: $rel.bak.$STAMP"
	fi
	echo
done < <(cd "$FIXDIR" && find . -type f | sed 's|^\./||' | sort)

echo "共处理 $N 个文件。"
if [ "$APPLY" -ne 1 ]; then
	echo "以上为预演，未写入任何文件。确认无误后执行："
	echo "    bash $0 -y"
	exit 0
fi

echo
echo "✅ 铺设完成。回滚方式（如有需要）："
echo "    find . -name '*.bak.$STAMP' -exec sh -c 'mv \"\$1\" \"\${1%.bak.$STAMP}\"' _ {} \\;"
