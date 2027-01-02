#!/usr/bin/env bash
# 应用 LTS 6.12.98~124 + ACK android16-6.12 顶端补丁系列（101 条）
# 用法:
#   ./apply-lts.sh --tree ~/android_kernel_xiaomi_common            # 预演
#   ./apply-lts.sh --tree ~/android_kernel_xiaomi_common -y         # 应用
#   ./apply-lts.sh --tree ~/android_kernel_xiaomi_common --rollback # 回滚
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$HERE/patches"
TREE="${KERNEL_TREE:-$HOME/android_kernel_xiaomi_common}"
DO_IT=0; ROLLBACK=0

while [ $# -gt 0 ]; do
	case "$1" in
	--tree) TREE="$2"; shift 2 ;;
	-y|--yes) DO_IT=1; shift ;;
	--rollback) ROLLBACK=1; DO_IT=1; shift ;;
	-h|--help) sed -n '2,7p' "$0"; exit 0 ;;
	*) echo "未知参数: $1"; exit 1 ;;
	esac
done

[ -d "$TREE/.git" ] || { echo "不是 git 仓库: $TREE"; exit 1; }
cd "$TREE" || exit 1
mapfile -t LIST < <(ls "$PATCH_DIR"/*.patch | sort)
echo "内核树: $TREE"; echo "补丁数: ${#LIST[@]}"; echo

if [ $ROLLBACK -eq 1 ]; then
	for ((i=${#LIST[@]}-1; i>=0; i--)); do
		p="${LIST[$i]}"
		if git apply --check -R "$p" 2>/dev/null; then
			git apply -R "$p" && echo "回滚 ok $(basename "$p")" || { echo "回滚失败 $(basename "$p")"; exit 1; }
		else
			echo "跳过(未应用) $(basename "$p")"
		fi
	done
	echo; echo "回滚完成"; exit 0
fi

fail=0
for p in "${LIST[@]}"; do
	if git apply --check "$p" 2>/tmp/.e; then
		if [ $DO_IT -eq 1 ]; then git apply "$p" && echo "应用 ok $(basename "$p")"; else echo "可应用  $(basename "$p")"; fi
	else
		echo "冲突    $(basename "$p") :: $(head -1 /tmp/.e)"; fail=$((fail+1))
	fi
done
echo
echo "结束: 冲突 $fail 条"
