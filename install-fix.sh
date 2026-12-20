#!/usr/bin/env bash
# ============================================================
# 把 fix/ 下的替换文件铺回内核树（先备份原文件）
# 用法：
#   bash install-fix.sh            # 在仓库根目录执行，预演
#   bash install-fix.sh -y         # 真正写入
# ============================================================
set -u

APPLY=0
[ "${1:-}" = "-y" ] && APPLY=1
HERE="$(cd "$(dirname "$0")" && pwd)"

if [ ! -f Makefile ] || [ ! -d drivers ]; then
	echo "!! 这里不是内核仓库根目录，已退出。"
	exit 1
fi

say() { printf '%s\n' "$*"; }

say "源目录：$HERE/fix"
say ""
(cd "$HERE/fix" && find . -type f | sed 's|^\./||') | while IFS= read -r rel; do
	src="$HERE/fix/$rel"
	if [ -e "$rel" ]; then
		if cmp -s "$src" "$rel"; then
			say "  = $rel （内容已一致，跳过）"
			continue
		fi
		say "  ~ $rel （覆盖，原文件备份为 $rel.bak）"
		if [ "$APPLY" -eq 1 ]; then
			cp -a "$rel" "$rel.bak" && cp "$src" "$rel" && chmod 644 "$rel"
		fi
	else
		say "  + $rel （新增文件）"
		if [ "$APPLY" -eq 1 ]; then
			mkdir -p "$(dirname "$rel")" && cp "$src" "$rel" && chmod 644 "$rel"
		fi
	fi
done

say ""
if [ "$APPLY" -eq 1 ]; then
	say "写入完成。git status 看一下，然后自己 commit。"
	say "注意：这一步只换文件，不改任何 Makefile/Kconfig 的挂接。"
	say "要让 WALT / iorap2 真正参与编译，再执行："
	say "  git apply --check 02-启用WALT与iorap2.patch && git apply 02-启用WALT与iorap2.patch"
else
	say "以上为预演。确认无误后执行：bash install-fix.sh -y"
fi
#（注：内容由AI生成）
