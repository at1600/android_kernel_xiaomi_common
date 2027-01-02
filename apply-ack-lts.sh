#!/usr/bin/env bash
# 把 ACK / LTS 6.12.70->97 里筛出来的补丁打到 at1600/android_kernel_xiaomi_common 的 12.26 树上
# 用法:
#   ./apply-ack-lts.sh --tree ~/android_kernel_xiaomi_common             # 预演(dry-run), 只检查
#   ./apply-ack-lts.sh --tree ~/android_kernel_xiaomi_common -y          # 真打
#   ./apply-ack-lts.sh --tree ~/android_kernel_xiaomi_common --rollback  # 逆序回滚
# 也支持 KERNEL_TREE=... 环境变量
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PATCH_DIR="$HERE/patches"
TREE="${KERNEL_TREE:-$HOME/android_kernel_xiaomi_common}"
DO_IT=0
ROLLBACK=0

while [ $# -gt 0 ]; do
	case "$1" in
	--tree) TREE="$2"; shift 2 ;;
	-y|--yes) DO_IT=1; shift ;;
	--rollback) ROLLBACK=1; DO_IT=1; shift ;;
	-h|--help) sed -n '2,9p' "$0"; exit 0 ;;
	*) echo "未知参数: $1"; exit 1 ;;
	esac
done

if [ ! -d "$TREE" ]; then
	echo "找不到内核树: $TREE  (用 --tree 指定)"; exit 1
fi
cd "$TREE" || exit 1
if [ ! -d .git ]; then
	echo "$TREE 不是 git 仓库, 拒绝操作"; exit 1
fi

mapfile -t LIST < <(ls "$PATCH_DIR"/*.patch 2>/dev/null | sort)
[ ${#LIST[@]} -eq 0 ] && { echo "patches 目录为空"; exit 1; }

echo "内核树: $TREE"
echo "补丁数: ${#LIST[@]}  模式: $([ $ROLLBACK -eq 1 ] && echo 回滚 || ([ $DO_IT -eq 1 ] && echo 应用 || echo 预演))"
echo

if [ $ROLLBACK -eq 1 ]; then
	for ((i=${#LIST[@]}-1; i>=0; i--)); do
		p="${LIST[$i]}"
		if git apply --check -R "$p" 2>/dev/null; then
			git apply -R "$p" && echo "回滚 ok   $(basename "$p")" || { echo "回滚失败   $(basename "$p")"; exit 1; }
		else
			echo "跳过(未应用) $(basename "$p")"
		fi
	done
	echo; echo "回滚完成"; exit 0
fi

fail=0
for p in "${LIST[@]}"; do
	if git apply --check "$p" 2>/tmp/.apply_err; then
		if [ $DO_IT -eq 1 ]; then
			git apply "$p" && echo "应用 ok   $(basename "$p")"
		else
			echo "可应用   $(basename "$p")"
		fi
	else
		echo "冲突     $(basename "$p")  -> $(head -1 /tmp/.apply_err)"
		fail=$((fail+1))
	fi
done

echo
if [ $DO_IT -eq 0 ]; then
	echo "预演结束: 冲突 $fail 条。加 -y 真正应用, 应用后记得 git diff 复查再编译。"
else
	echo "应用结束: 冲突 $fail 条。编译前先 git diff 看一遍, 出问题用 --rollback 回退。"
fi
