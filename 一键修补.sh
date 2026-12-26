#!/usr/bin/env bash
# ============================================================
#  ADIOS 功耗补丁 —— 一键修补
#  基线：at1600/android_kernel_xiaomi_common  12.26  (HEAD 23cc46955 "1222")
#  范围：block/adios.c 单文件，7 处改动
#
#  用法：
#    bash 一键修补.sh                 # 在当前目录（或向上找）的内核树里直接打补丁
#    bash 一键修补.sh -d ~/work/xx    # 指定内核树根目录
#    bash 一键修补.sh -n              # 只检查能否干净应用，不改文件
#    bash 一键修补.sh -r              # 回滚到打补丁之前
#    bash 一键修补.sh -s              # 只看当前状态
#
#  行为：
#    1. 自动定位内核树（含 block/adios.c 的目录）
#    2. 先把 block/adios.c 完整备份到 .fix-backup/adios-power-<时间戳>/
#    3. 优先 git apply，非 git 树自动退到 patch -p1 -F 3
#    4. 打完后逐条核对 6 个特征串，对不上就自动还原并报错
#    5. 已打过则跳过，重复执行安全
# ============================================================

set -u

FIX_NAME="adios-power"
DIR=""
DRY=0
ROLLBACK=0
STATUS=0

RED=''; GRN=''; YEL=''; RST=''
if [ -t 1 ]; then RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; RST=$'\033[0m'; fi

say()  { printf '%s\n' "$*"; }
ok()   { printf '%s[x]%s %s\n' "$GRN" "$RST" "$*"; }
warn() { printf '%s[!]%s %s\n' "$YEL" "$RST" "$*"; }
die()  { printf '%s[x]%s %s\n' "$RED" "$RST" "$*" >&2; exit 1; }

usage() {
	cat <<'U'
用法：
  bash 一键修补.sh                 在当前目录（或向上找）的内核树里直接打补丁
  bash 一键修补.sh -d ~/work/xx    指定内核树根目录
  bash 一键修补.sh -n              只检查能否干净应用，不改文件
  bash 一键修补.sh -r              回滚到打补丁之前
  bash 一键修补.sh -s              只看当前状态

行为：
  1. 自动定位内核树（含 block/adios.c 的目录）
  2. 先把 block/adios.c 备份到 .fix-backup/adios-power-<时间戳>/
  3. 优先 git apply，非 git 树自动退到 patch -p1 -F 3
  4. 打完后逐条核对 6 个特征串，对不上自动还原并报错
  5. 已打过则跳过，重复执行安全
U
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		-d|--dir)      DIR="${2:-}"; shift 2 ;;
		-n|--dry-run)  DRY=1; shift ;;
		-r|--rollback) ROLLBACK=1; shift ;;
		-s|--status)   STATUS=1; shift ;;
		-h|--help)     usage ;;
		*)             die "未知参数：$1（-h 看用法）" ;;
	esac
done

# ---------- 1. 定位内核树 ----------
if [ -z "$DIR" ]; then
	p="$PWD"
	for _ in 1 2 3 4 5 6; do
		if [ -f "$p/block/adios.c" ]; then DIR="$p"; break; fi
		if [ "$p" = "/" ]; then break; fi
		p="$(dirname "$p")"
	done
	if [ -z "$DIR" ]; then
		p="$(cd "$(dirname "$0")" && pwd)"
		for _ in 1 2 3 4 5 6; do
			if [ -f "$p/block/adios.c" ]; then DIR="$p"; break; fi
			if [ "$p" = "/" ]; then break; fi
			p="$(dirname "$p")"
		done
	fi
fi

[ -n "$DIR" ] || die "找不到内核树（向上 6 层没有 block/adios.c）。用 -d 指定仓库根目录。"
[ -d "$DIR" ] || die "目录不存在：$DIR"
[ -f "$DIR/block/adios.c" ] || die "$DIR 下没有 block/adios.c，不像是这个内核树。"

DIR="$(cd "$DIR" && pwd)"
F="$DIR/block/adios.c"
BK_ROOT="$DIR/.fix-backup"

say "内核树：$DIR"
if git -C "$DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	HEAD="$(git -C "$DIR" log --oneline -1 2>/dev/null)"
	say "Git HEAD：$HEAD"
else
	warn "不是 git 仓库，将用 patch -p1 -F 3 应用（不能 git checkout 回滚，回滚走备份目录）"
fi
say ""

# ---------- 状态探测 ----------
is_applied() { grep -q 'LM_UPDATE_INTERVAL_MS' "$F" 2>/dev/null; }

if [ "$STATUS" = 1 ]; then
	if is_applied; then ok "当前：已打补丁"
	else warn "当前：未打补丁（基线状态）"; fi
	say "备份目录：$BK_ROOT"
	[ -d "$BK_ROOT" ] && ls -1d "$BK_ROOT/$FIX_NAME-"* 2>/dev/null || true
	exit 0
fi

# ---------- 2. 回滚 ----------
if [ "$ROLLBACK" = 1 ]; then
	latest="$(ls -1d "$BK_ROOT/$FIX_NAME-"* 2>/dev/null | sort | tail -1)"
	[ -n "$latest" ] || die "没有找到备份目录 $BK_ROOT/$FIX_NAME-*，无法回滚。"
	[ -f "$latest/adios.c" ] || die "备份不完整：$latest/adios.c 不存在。"
	say "使用备份：$latest"
	if [ "$DRY" = 1 ]; then
		if [ -f "$latest/original.sha256" ]; then
			say "备份校验：$(sha256sum "$latest/adios.c" | awk '{print $1}')"
			say "预期    ：$(cat "$latest/original.sha256")"
		fi
		warn "--dry-run：未改动任何文件。"
		exit 0
	fi
	cp -a "$latest/adios.c" "$F"
	if is_applied; then
		die "回滚后仍检测到补丁特征，请手动处理。"
	fi
	ok "已回滚到打补丁之前的状态（block/adios.c 已还原）"
	exit 0
fi

# ---------- 3. 已打过则直接退出 ----------
if is_applied; then
	ok "补丁已在当前树里，跳过（重复执行安全）"
	say "如需重来：bash $0 -r"
	exit 0
fi

# ---------- 4. 备份 ----------
stamp="$(date +%Y%m%d-%H%M%S)"
BK="$BK_ROOT/$FIX_NAME-$stamp"

if [ "$DRY" = 1 ]; then
	warn "--dry-run：不做备份、不改文件，只检查补丁能不能干净应用。"
else
	mkdir -p "$BK" || die "无法创建备份目录：$BK"
	cp -a "$F" "$BK/adios.c" || die "备份失败"
	sha256sum "$F" | awk '{print $1}' > "$BK/original.sha256"
	ok "已备份：$BK/adios.c"
fi

# ---------- 5. 写入补丁 ----------
PATCH_TMP="$(mktemp 2>/dev/null || echo "/tmp/adios-power.$$")"
cleanup() { rm -f "$PATCH_TMP" 2>/dev/null || true; }
trap cleanup EXIT

cat > "$PATCH_TMP" <<'PATCH_EOF'
diff --git a/block/adios.c b/block/adios.c
index 08a005883..d2a5724ea 100644
--- a/block/adios.c
+++ b/block/adios.c
@@ -140,6 +140,13 @@ enum adios_batch_order {
 #define LM_OUTLIER_PERCENTILE     99
 #define LM_LAT_BUCKET_COUNT       64
 
+/* Period at which the latency-model timer folds samples into the model.
+ * The model itself only acts on a new batch every LM_INTERVAL_THRESHOLD ms,
+ * or every LM_SAMPLES_THRESHOLD samples, so a shorter period only buys
+ * extra timer wakeups and GFP_ATOMIC allocations on an otherwise idle CPU.
+ */
+#define LM_UPDATE_INTERVAL_MS      400
+
 #define ADIOS_PQ_LEVELS 2
 #define ADIOS_DL_TYPES  2
 #define ADIOS_BQ_PAGES  2
@@ -203,6 +210,9 @@ struct latency_model {
 	spinlock_t update_lock;
 	struct latency_model_params __rcu *params;
 
+	// Weight of the samples sitting in the buckets, not folded in yet
+	atomic64_t pending;
+
 	// Per-CPU buckets to avoid lock contention on the completion path
 	struct lm_buckets __percpu *pcpu_buckets;
 
@@ -466,6 +476,7 @@ static void lm_reset_pcpu_buckets(struct latency_model *model) {
 	int cpu;
 	for_each_possible_cpu(cpu)
 		reset_buckets(per_cpu_ptr(model->pcpu_buckets, cpu));
+	atomic64_set(&model->pending, 0);
 }
 
 // Update the latency model parameters and statistics
@@ -473,6 +484,7 @@ static void latency_model_update(
 		struct adios_data *ad, struct latency_model *model) {
 	u64 now;
 	u64 small_weight, large_weight;
+	s64 pending;
 	bool time_elapsed;
 	bool small_processed = false, large_processed = false;
 	struct lm_buckets *aggr = ad->aggr_buckets;
@@ -487,6 +499,28 @@ static void latency_model_update(
 
 	old_params = rcu_dereference_protected(model->params,
 				lockdep_is_held(&model->update_lock));
+
+	pending = atomic64_read(&model->pending);
+
+	/*
+	 * Nothing the model would act on yet. Bail out before copying the
+	 * parameters and walking the per-CPU buckets: the buckets are plain
+	 * accumulators, so folding them can wait for either LM_INTERVAL_THRESHOLD
+	 * ms or LM_SAMPLES_THRESHOLD samples.
+	 *
+	 * The model is only skipped when there is nothing to learn (no pending
+	 * samples) or when it is already initialized and would not act on this
+	 * batch anyway. An uninitialized model with samples still bootstraps
+	 * immediately, exactly like before.
+	 */
+	if (pending < LM_SAMPLES_THRESHOLD &&
+	    old_params->last_update_jiffies +
+			msecs_to_jiffies(LM_INTERVAL_THRESHOLD) > jiffies &&
+	    (!pending || (old_params->base && old_params->slope))) {
+		spin_unlock_irqrestore(&model->update_lock, flags);
+		return;
+	}
+
 	new_params = kmemdup(old_params, sizeof(*new_params), GFP_ATOMIC);
 	if (!new_params) {
 		spin_unlock_irqrestore(&model->update_lock, flags);
@@ -535,6 +569,7 @@ static void latency_model_update(
 		small_processed = lm_update_small_buckets(model, new_params,
 			aggr->small_bucket, small_weight, !new_params->base);
 		memset(&aggr->small_bucket[0], 0, sizeof(aggr->small_bucket));
+		atomic64_sub(small_weight, &model->pending);
 	}
 	// Update large buckets
 	if (large_weight && (time_elapsed ||
@@ -542,6 +577,7 @@ static void latency_model_update(
 		large_processed = lm_update_large_buckets(model, new_params,
 			aggr->large_bucket, large_weight, !new_params->slope);
 		memset(&aggr->large_bucket[0], 0, sizeof(aggr->large_bucket));
+		atomic64_sub(large_weight, &model->pending);
 	}
 
 	// Update the base parameter if small bucket was processed
@@ -606,6 +642,7 @@ static void latency_model_input(struct adios_data *ad,
 		buckets->small_bucket[bucket_index].sum_of_weights += weight;
 		buckets->small_bucket[bucket_index].weighted_sum_latency +=
 			latency * weight;
+		atomic64_add(weight, &model->pending);
 
 		local_irq_restore(flags);
 
@@ -630,6 +667,7 @@ static void latency_model_input(struct adios_data *ad,
 			latency * weight;
 		buckets->large_bucket[bucket_index].weighted_sum_block_size +=
 			block_size * weight;
+		atomic64_add(weight, &model->pending);
 
 		local_irq_restore(flags);
 	}
@@ -1433,7 +1471,8 @@ static void adios_completed_request(struct request *rq, u64 now) {
 
 	latency_model_input(ad, &ad->latency_model[optype],
 		rd->block_size, latency, rd->pred_lat, weight);
-	timer_reduce(&ad->update_timer, jiffies + msecs_to_jiffies(100));
+	timer_reduce(&ad->update_timer,
+		jiffies + msecs_to_jiffies(LM_UPDATE_INTERVAL_MS));
 }
 
 // Clean up after a request is finished
@@ -1695,6 +1734,7 @@ static ssize_t adios_lat_model_##name##_store( \
 		return -EINVAL; \
 	sideload_latency_model(model, base, slope); \
 	reset_buckets(ad->aggr_buckets); \
+	atomic64_set(&model->pending, 0); \
 	return count; \
 } \
 static ssize_t adios_lat_target_##name##_show( \
@@ -1880,6 +1920,10 @@ static ssize_t adios_reset_lat_model_store(
 			sideload_latency_model(model, params[i][0], params[i][1]);
 		}
 	}
+	// Both modes above cleared the per-CPU buckets of the models they touch.
+	// Make sure the aggregate leftovers of every model are gone as well.
+	for (u8 i = 0; i < ADIOS_OPTYPES; i++)
+		atomic64_set(&ad->latency_model[i].pending, 0);
 	reset_buckets(ad->aggr_buckets);
 
 	return count;
PATCH_EOF

[ -s "$PATCH_TMP" ] || die "补丁写入失败（临时文件为空）"

# ---------- 6. 预检 ----------
APPLIER=""
if git -C "$DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	if git -C "$DIR" apply --check "$PATCH_TMP" 2>/dev/null; then
		APPLIER="git"
	else
		if ( cd "$DIR" && patch -p1 -F 3 --dry-run < "$PATCH_TMP" >/dev/null 2>&1 ); then
			APPLIER="patch"
		else
			warn "git apply --check 失败，patch --dry-run 也失败："
			( cd "$DIR" && patch -p1 -F 3 --dry-run < "$PATCH_TMP" ) 2>&1 | sed 's/^/    /'
			die "block/adios.c 已被改过，和 23cc46955 基线不一致。请先 git checkout -- block/adios.c 再试。"
		fi
	fi
else
	if ( cd "$DIR" && patch -p1 -F 3 --dry-run < "$PATCH_TMP" >/dev/null 2>&1 ); then
		APPLIER="patch"
	else
		( cd "$DIR" && patch -p1 -F 3 --dry-run < "$PATCH_TMP" ) 2>&1 | sed 's/^/    /'
		die "补丁无法应用：block/adios.c 与基线不一致。"
	fi
fi
ok "预检通过（应用方式：$APPLIER）"

if [ "$DRY" = 1 ]; then
	ok "可以干净应用。加 -d 去掉 --dry-run 即可实打。"
	exit 0
fi

# ---------- 7. 应用 ----------
if [ "$APPLIER" = "git" ]; then
	git -C "$DIR" apply "$PATCH_TMP" || { cp -a "$BK/adios.c" "$F"; die "git apply 失败，已自动还原。"; }
else
	( cd "$DIR" && patch -p1 -F 3 < "$PATCH_TMP" ) >/dev/null 2>&1 \
		|| { cp -a "$BK/adios.c" "$F"; rm -f "$F.rej" "$F.orig"; die "patch 失败，已自动还原。"; }
fi

# ---------- 8. 校验 ----------
cnt() { grep -c -- "$1" "$F" 2>/dev/null || true; }
fail=""
chk() {
	got="$(cnt "$1")"; [ -z "$got" ] && got=0
	if [ "$got" != "$2" ]; then fail="$fail\n    $1 : 期望 $2，实际 $got"; fi
}

chk 'LM_UPDATE_INTERVAL_MS' 2
chk 'atomic64_t pending' 1
chk 'pending = atomic64_read(&model->pending)' 1
chk 'atomic64_add(weight, &model->pending)' 2
chk 'atomic64_sub(small_weight' 1
chk 'atomic64_sub(large_weight' 1

if [ -n "$fail" ]; then
	printf '%s[x]%s 校验不通过：%b\n' "$RED" "$RST" "$fail" >&2
	cp -a "$BK/adios.c" "$F"
	[ "$APPLIER" = "git" ] && git -C "$DIR" checkout -- block/adios.c 2>/dev/null
	die "已自动还原 block/adios.c"
fi

ok "补丁已应用，6 项特征串全部核对通过"

if git -C "$DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
	say ""
	say "改动概览："
	git -C "$DIR" diff --stat -- block/adios.c | sed 's/^/    /'
fi

say ""
say "回滚：bash $0 -r        （备份在 $BK）"
say ""
say "下一步（不做这三步，这个补丁在设备上没有任何效果）："
say "  1) arch/arm64/configs/gki_defconfig 加："
say "       CONFIG_MQ_IOSCHED_ADIOS=y"
say "       CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y"
say "  2) 编译 -> fastboot boot 起来，确认 /sys/block/sda/queue/scheduler 显示 [adios]"
say "  3) 灭屏静置 10 分钟对比 /sys/class/power_supply/battery/current_now"
#（注：内容由AI生成）
