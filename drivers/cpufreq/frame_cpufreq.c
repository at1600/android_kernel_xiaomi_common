// SPDX-License-Identifier: GPL-2.0-only
/*
 * frame_cpufreq - 按实际呈现帧率分档调整 CPU 频率（内核级）
 *
 * 思路：
 *   统计"真实呈现的帧"间隔 —— 默认取 DRM 的 drm_vblank_event_delivered
 *   tracepoint（每次 frame 提交时由 DRM 核心在 vblank 上投递，等于内容帧率，
 *   Android 上 SurfaceFlinger 每合成一帧就会排一个 vblank event），
 *   在滑动窗口内算 fps，再按 120 / 90 / 60 / 30 四档套用频率表。
 *
 *   频率通过 freq_qos 的 FREQ_QOS_MIN / FREQ_QOS_MAX 请求挂在
 *   policy->constraints 上，只做"加约束"，不会覆盖 thermal / 厂商 boost 的请求
 *   （MIN 取所有请求的最大值，MAX 取所有请求的最小值）。
 *
 *   升档需要连续 stable_windows 个窗口确认（防抖），降档立即生效（省电优先）。
 *
 * 帧源（三选一，运行时自动选择）：
 *   1) DRM tracepoint（推荐，零改动）：CONFIG_FRAME_CPUFREQ_DRM_HOOK=y
 *   2) 显示驱动直接调用 frame_cpufreq_notify_frame()（最准，需一行 hook）
 *   3) 用户态 echo 1 > /sys/kernel/frame_cpufreq/tick（调试用）
 *
 * 作者：为 6.12 / SM8850 定制，纯标准内核 API，无厂商依赖。
 */

#define pr_fmt(fmt) "frame_cpufreq: " fmt

#include <linux/kernel.h>
#include <linux/module.h>
#include <linux/init.h>
#include <linux/ktime.h>
#include <linux/spinlock.h>
#include <linux/mutex.h>
#include <linux/workqueue.h>
#include <linux/cpufreq.h>
#include <linux/pm_qos.h>
#include <linux/cpu.h>
#include <linux/cpumask.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>
#include <linux/notifier.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/math64.h>
#include <linux/version.h>
#include <linux/frame_cpufreq.h>

#if IS_ENABLED(CONFIG_FRAME_CPUFREQ_DRM_HOOK)
/* DRM 的 tracepoint 定义没有装到 include/trace/events 下，
 * 只能按相对路径引用（与 drm_vblank.c 的用法一致）。 */
#include "../gpu/drm/drm_trace.h"
#endif

#define FC_MAX_CLUSTER		4	/* 最多 4 个 cpufreq policy（小/中/大/超大） */
#define FC_LEVELS		5	/* level 0..4 */
#define FC_L120			4
#define FC_L90			3
#define FC_L60			2
#define FC_L30			1
#define FC_L_IDLE		0

#define FC_MIN_GAP_NS		2000000ULL	/* 2ms，过滤重复/异常密集的帧事件 */
#define FC_DEF_WINDOW_MS	200
#define FC_MIN_WINDOW_MS	50
#define FC_MAX_WINDOW_MS	2000
#define FC_DEF_MIN_FRAMES	4
#define FC_DEF_STABLE		2
#define FC_DEF_IDLE_MS		600		/* 600ms 无帧 → level 0 */

struct fc_cluster {
	struct cpufreq_policy	*policy;
	struct freq_qos_request	qos_min;
	struct freq_qos_request	qos_max;
	bool			qos_added;
};

struct frame_cpufreq {
	struct kobject		*kobj;
	struct mutex		lock;		/* 配置 / 频率表 / apply 串行化 */
	spinlock_t		stat_lock;	/* 帧窗口计数（中断上下文） */

	/* 帧窗口 */
	bool			win_active;
	ktime_t			last_ns;
	ktime_t			win_start;
	u32			win_frames;
	u64			win_max_gap_ns;

	/* 配置 */
	bool			enabled;
	unsigned int		window_ms;
	unsigned int		min_frames;
	unsigned int		stable_windows;
	unsigned int		idle_ms;
	u32			thr[FC_LEVELS - 1];	/* L1..L4 的 fps 门槛 */
	u8			pct_min[FC_MAX_CLUSTER][FC_LEVELS];
	u8			pct_max[FC_MAX_CLUSTER][FC_LEVELS];

	/* 运行态 */
	int			level;
	int			candidate;
	unsigned int		cand_count;
	int			force_level;	/* -1 = 自动 */

	/* 统计 */
	u64			win_total;
	u32			last_fps;
	u32			last_frames;
	u32			last_elapsed_ms;
	u32			last_max_gap_ms;
	unsigned int		applied_khz[FC_MAX_CLUSTER];
	unsigned int		applied_max_khz[FC_MAX_CLUSTER];

	struct fc_cluster	clusters[FC_MAX_CLUSTER];
	int			nclusters;

	struct work_struct	apply_work;
	struct delayed_work	idle_work;
	struct work_struct	rescan_work;
	struct notifier_block	cpufreq_nb;
};

static struct frame_cpufreq fc;
static struct workqueue_struct *fc_wq;

/* 默认频率表：档位 -> 各 cluster 的 min% / max%（max>=100 表示不设上限） */
static const u8 fc_def_pct[FC_MAX_CLUSTER][FC_LEVELS][2] = {
	/* 小核 */
	[0] = { [FC_L120] = { 60, 100 }, [FC_L90] = { 50, 95 },
		[FC_L60]  = { 40,  80 }, [FC_L30] = { 30, 65 },
		[FC_L_IDLE] = { 0, 100 } },
	/* 大核 */
	[1] = { [FC_L120] = { 70, 100 }, [FC_L90] = { 60, 95 },
		[FC_L60]  = { 50,  80 }, [FC_L30] = { 35, 65 },
		[FC_L_IDLE] = { 0, 100 } },
	/* 超大核 / 更多超大核 */
	[2] = { [FC_L120] = { 85, 100 }, [FC_L90] = { 70, 95 },
		[FC_L60]  = { 55,  85 }, [FC_L30] = { 40, 70 },
		[FC_L_IDLE] = { 0, 100 } },
	[3] = { [FC_L120] = { 85, 100 }, [FC_L90] = { 70, 95 },
		[FC_L60]  = { 55,  85 }, [FC_L30] = { 40, 70 },
		[FC_L_IDLE] = { 0, 100 } },
};

static const char * const fc_level_name[FC_LEVELS] = {
	"idle", "30fps", "60fps", "90fps", "120fps"
};

/* ------------------------------------------------------------------ 工具 */

static inline bool fc_qos_added(const struct fc_cluster *c)
{
	return c->qos_added;
}

static unsigned int fc_pct_to_khz(struct cpufreq_policy *policy, u8 pct)
{
	u64 f = (u64)policy->cpuinfo.max_freq * pct;

	do_div(f, 100);
	return clamp_val((unsigned int)f, policy->cpuinfo.min_freq,
			 policy->cpuinfo.max_freq);
}

static int fc_fps_to_level(u32 fps)
{
	if (fps >= fc.thr[3])
		return FC_L120;
	if (fps >= fc.thr[2])
		return FC_L90;
	if (fps >= fc.thr[1])
		return FC_L60;
	if (fps >= fc.thr[0])
		return FC_L30;
	return FC_L_IDLE;
}

/* --------------------------------------------------------------- 频率下发 */

/* 调用者需持有 fc.lock */
static void fc_set_level_locked(int level)
{
	int i;

	for (i = 0; i < fc.nclusters; i++) {
		struct fc_cluster *c = &fc.clusters[i];
		struct cpufreq_policy *policy = c->policy;
		unsigned int min_khz, max_khz;

		if (!fc_qos_added(c))
			continue;

		if (level == FC_L_IDLE) {
			min_khz = FREQ_QOS_MIN_DEFAULT_VALUE;
			max_khz = FREQ_QOS_MAX_DEFAULT_VALUE;
		} else {
			min_khz = fc_pct_to_khz(policy, fc.pct_min[i][level]);
			if (fc.pct_max[i][level] >= 100)
				max_khz = FREQ_QOS_MAX_DEFAULT_VALUE;
			else
				max_khz = fc_pct_to_khz(policy,
							fc.pct_max[i][level]);
			if (max_khz < min_khz)
				max_khz = min_khz;
		}

		freq_qos_update_request(&c->qos_min, min_khz);
		freq_qos_update_request(&c->qos_max, max_khz);

		fc.applied_khz[i] = min_khz;
		fc.applied_max_khz[i] = (max_khz == FREQ_QOS_MAX_DEFAULT_VALUE) ?
					policy->cpuinfo.max_freq : max_khz;
	}

	fc.level = level;
	fc.candidate = level;
	fc.cand_count = fc.stable_windows;
	pr_debug("level -> %s(%d)\n", fc_level_name[level], level);
}

static void fc_release_all_locked(void)
{
	int i;

	for (i = 0; i < fc.nclusters; i++) {
		struct fc_cluster *c = &fc.clusters[i];

		if (!fc_qos_added(c))
			continue;
		freq_qos_update_request(&c->qos_min, FREQ_QOS_MIN_DEFAULT_VALUE);
		freq_qos_update_request(&c->qos_max, FREQ_QOS_MAX_DEFAULT_VALUE);
	}
	fc.level = FC_L_IDLE;
	fc.candidate = FC_L_IDLE;
	fc.cand_count = 0;
}

/* --------------------------------------------------------------- 策略绑定 */

static void fc_cluster_drop_locked(int idx)
{
	struct fc_cluster *c = &fc.clusters[idx];

	if (fc_qos_added(c)) {
		freq_qos_update_request(&c->qos_min, FREQ_QOS_MIN_DEFAULT_VALUE);
		freq_qos_update_request(&c->qos_max, FREQ_QOS_MAX_DEFAULT_VALUE);
		freq_qos_remove_request(&c->qos_max);
		freq_qos_remove_request(&c->qos_min);
		c->qos_added = false;
	}
	if (c->policy) {
		cpufreq_cpu_put(c->policy);
		c->policy = NULL;
	}
	memmove(&fc.clusters[idx], &fc.clusters[fc.nclusters - 1],
		sizeof(struct fc_cluster));
	memset(&fc.clusters[fc.nclusters - 1], 0, sizeof(struct fc_cluster));
	fc.nclusters--;
}

/* cpufreq_cpu_get() 对同一 cluster 的不同 CPU 返回同一个 policy 指针，
 * 因此用指针判重（不能用 policy->cpu，它只是该 cluster 的代表 CPU）。
 */
static bool fc_has_policy(struct cpufreq_policy *policy)
{
	int i;

	for (i = 0; i < fc.nclusters; i++)
		if (fc.clusters[i].policy == policy)
			return true;
	return false;
}

static int fc_cluster_add_locked(struct cpufreq_policy *policy)
{
	struct fc_cluster *c;
	int idx, ret;

	if (fc.nclusters >= FC_MAX_CLUSTER)
		return -ENOSPC;

	idx = fc.nclusters;
	c = &fc.clusters[idx];
	memset(c, 0, sizeof(*c));
	c->policy = policy;

	ret = freq_qos_add_request(&policy->constraints, &c->qos_min,
				   FREQ_QOS_MIN, FREQ_QOS_MIN_DEFAULT_VALUE);
	if (ret < 0) {
		pr_err("cpu%u: add min qos failed (%d)\n", policy->cpu, ret);
		c->policy = NULL;
		return ret;
	}
	ret = freq_qos_add_request(&policy->constraints, &c->qos_max,
				   FREQ_QOS_MAX, FREQ_QOS_MAX_DEFAULT_VALUE);
	if (ret < 0) {
		pr_err("cpu%u: add max qos failed (%d)\n", policy->cpu, ret);
		freq_qos_remove_request(&c->qos_min);
		c->policy = NULL;
		return ret;
	}

	c->qos_added = true;
	fc.nclusters++;
	pr_info("cluster%d: cpu%u, %u-%u kHz\n", idx, policy->cpu,
		policy->cpuinfo.min_freq, policy->cpuinfo.max_freq);
	return 0;
}

static void fc_rescan_work(struct work_struct *work)
{
	unsigned int cpu;
	int i;

	mutex_lock(&fc.lock);

	/* 先全部解绑（policy 创建/销毁是低频事件，简单可靠） */
	for (i = fc.nclusters - 1; i >= 0; i--)
		fc_cluster_drop_locked(i);

	for_each_online_cpu(cpu) {
		struct cpufreq_policy *policy;

		policy = cpufreq_cpu_get(cpu);
		if (!policy)
			continue;
		if (fc_has_policy(policy)) {	/* 同 cluster 的其它 CPU */
			cpufreq_cpu_put(policy);
			continue;
		}
		if (fc_cluster_add_locked(policy))
			cpufreq_cpu_put(policy);
		/* 成功时保持 policy 引用，直到解绑 */
	}

	if (fc.enabled && fc.force_level < 0)
		fc_set_level_locked(fc.level);
	else if (fc.force_level >= 0)
		fc_set_level_locked(fc.force_level);

	mutex_unlock(&fc.lock);
}

/* --------------------------------------------------------------- 帧窗口 */

/*
 * 帧事件入口：可在任何上下文（含硬中断）调用。
 * 只做计数，真正算 fps / 下发频率在 workqueue 里做。
 */
void frame_cpufreq_notify_frame(void)
{
	unsigned long flags;
	ktime_t now;
	u64 gap, elapsed;
	bool kick = false;

	spin_lock_irqsave(&fc.stat_lock, flags);
	if (unlikely(!fc.enabled))
		goto out;

	now = ktime_get();
	if (!fc.win_active) {
		fc.win_active = true;
		fc.win_start = now;
		fc.last_ns = now;
		fc.win_frames = 0;
		fc.win_max_gap_ns = 0;
		goto out;
	}

	gap = ktime_to_ns(ktime_sub(now, fc.last_ns));
	if (unlikely(gap < FC_MIN_GAP_NS))
		goto out;			/* 同一帧重复上报 */

	fc.last_ns = now;
	fc.win_frames++;
	if (gap > fc.win_max_gap_ns)
		fc.win_max_gap_ns = gap;

	elapsed = ktime_to_ns(ktime_sub(now, fc.win_start));
	if ((fc.win_frames >= fc.min_frames &&
	     elapsed >= (u64)fc.window_ms * NSEC_PER_MSEC) ||
	    elapsed >= (u64)fc.window_ms * 4 * NSEC_PER_MSEC)
		kick = true;
out:
	spin_unlock_irqrestore(&fc.stat_lock, flags);

	if (kick)
		queue_work(fc_wq, &fc.apply_work);
}
EXPORT_SYMBOL_GPL(frame_cpufreq_notify_frame);

static void fc_apply_work(struct work_struct *work)
{
	unsigned long flags;
	u32 frames;
	u64 elapsed, max_gap;
	u32 fps;
	int level;

	mutex_lock(&fc.lock);
	if (!fc.enabled)
		goto out_unlock;

	spin_lock_irqsave(&fc.stat_lock, flags);
	frames = fc.win_frames;
	elapsed = fc.win_active ?
		  ktime_to_ns(ktime_sub(fc.last_ns, fc.win_start)) : 0;
	max_gap = fc.win_max_gap_ns;
	fc.win_frames = 0;
	fc.win_max_gap_ns = 0;
	fc.win_active = true;
	fc.win_start = fc.last_ns;
	spin_unlock_irqrestore(&fc.stat_lock, flags);

	if (!elapsed)
		goto out_unlock;

	fps = (u32)div_u64((u64)frames * NSEC_PER_SEC, elapsed);
	fc.last_fps = fps;
	fc.last_frames = frames;
	fc.last_elapsed_ms = (u32)div_u64(elapsed, NSEC_PER_MSEC);
	fc.last_max_gap_ms = (u32)div_u64(max_gap, NSEC_PER_MSEC);
	fc.win_total++;

	level = fc_fps_to_level(fps);
	if (fc.force_level >= 0)
		level = fc.force_level;

	if (level == fc.level) {
		fc.candidate = level;
		fc.cand_count = 0;
		goto out_unlock;
	}

	if (level == fc.candidate) {
		if (fc.cand_count < UINT_MAX)
			fc.cand_count++;
	} else {
		fc.candidate = level;
		fc.cand_count = 1;
	}

	/*
	 * 降档立即生效（少给频率只会更省电）；
	 * 升档要求连续 stable_windows 个窗口都指向同一档，避免抖振。
	 */
	if (level < fc.level || fc.cand_count >= fc.stable_windows)
		fc_set_level_locked(level);

out_unlock:
	mutex_unlock(&fc.lock);
	/* 没有新帧时靠它回落到 idle 档 */
	schedule_delayed_work(&fc.idle_work,
			      msecs_to_jiffies(fc.idle_ms));
}

static void fc_idle_work(struct work_struct *work)
{
	unsigned long flags;
	bool stale = false;
	ktime_t now = ktime_get();

	spin_lock_irqsave(&fc.stat_lock, flags);
	if (!fc.win_active ||
	    ktime_to_ns(ktime_sub(now, fc.last_ns)) > (u64)fc.idle_ms * NSEC_PER_MSEC) {
		fc.win_active = false;
		fc.win_frames = 0;
		fc.win_max_gap_ns = 0;
		stale = true;
	}
	spin_unlock_irqrestore(&fc.stat_lock, flags);

	if (!stale)
		return;

	mutex_lock(&fc.lock);
	if (fc.enabled && fc.force_level < 0 && fc.level != FC_L_IDLE)
		fc_set_level_locked(FC_L_IDLE);
	mutex_unlock(&fc.lock);
}

/* --------------------------------------------------------------- cpufreq */

static int fc_cpufreq_notifier(struct notifier_block *nb, unsigned long event,
			       void *data)
{
	switch (event) {
	case CPUFREQ_CREATE_POLICY:
	case CPUFREQ_REMOVE_POLICY:
		queue_work(fc_wq, &fc.rescan_work);
		break;
	default:
		break;
	}
	return NOTIFY_OK;
}

/* --------------------------------------------------------------- sysfs */

static ssize_t enable_show(struct kobject *kobj, struct kobj_attribute *attr,
			   char *buf)
{
	return sysfs_emit(buf, "%u\n", fc.enabled ? 1 : 0);
}

static ssize_t enable_store(struct kobject *kobj, struct kobj_attribute *attr,
			    const char *buf, size_t count)
{
	unsigned int val;
	int ret;

	ret = kstrtouint(buf, 0, &val);
	if (ret)
		return ret;

	mutex_lock(&fc.lock);
	if (val) {
		unsigned long flags;

		fc.enabled = true;
		fc.candidate = FC_L_IDLE;
		fc.cand_count = 0;
		spin_lock_irqsave(&fc.stat_lock, flags);
		fc.win_active = false;
		fc.win_frames = 0;
		fc.win_max_gap_ns = 0;
		spin_unlock_irqrestore(&fc.stat_lock, flags);
		schedule_delayed_work(&fc.idle_work,
				      msecs_to_jiffies(fc.idle_ms));
	} else {
		fc.enabled = false;
		fc_release_all_locked();
		cancel_delayed_work(&fc.idle_work);
	}
	mutex_unlock(&fc.lock);

	return count;
}

static ssize_t window_ms_show(struct kobject *kobj, struct kobj_attribute *attr,
			      char *buf)
{
	return sysfs_emit(buf, "%u\n", fc.window_ms);
}

static ssize_t window_ms_store(struct kobject *kobj, struct kobj_attribute *attr,
			       const char *buf, size_t count)
{
	unsigned int val;
	int ret = kstrtouint(buf, 0, &val);

	if (ret)
		return ret;
	val = clamp_val(val, FC_MIN_WINDOW_MS, FC_MAX_WINDOW_MS);
	mutex_lock(&fc.lock);
	fc.window_ms = val;
	mutex_unlock(&fc.lock);
	return count;
}

static ssize_t min_frames_show(struct kobject *kobj, struct kobj_attribute *attr,
			       char *buf)
{
	return sysfs_emit(buf, "%u\n", fc.min_frames);
}

static ssize_t min_frames_store(struct kobject *kobj, struct kobj_attribute *attr,
				const char *buf, size_t count)
{
	unsigned int val;
	int ret = kstrtouint(buf, 0, &val);

	if (ret)
		return ret;
	fc.min_frames = clamp_val(val, 2, 1000);
	return count;
}

static ssize_t stable_windows_show(struct kobject *kobj,
				   struct kobj_attribute *attr, char *buf)
{
	return sysfs_emit(buf, "%u\n", fc.stable_windows);
}

static ssize_t stable_windows_store(struct kobject *kobj,
				    struct kobj_attribute *attr,
				    const char *buf, size_t count)
{
	unsigned int val;
	int ret = kstrtouint(buf, 0, &val);

	if (ret)
		return ret;
	mutex_lock(&fc.lock);
	fc.stable_windows = clamp_val(val, 1, 20);
	mutex_unlock(&fc.lock);
	return count;
}

static ssize_t idle_ms_show(struct kobject *kobj, struct kobj_attribute *attr,
			    char *buf)
{
	return sysfs_emit(buf, "%u\n", fc.idle_ms);
}

static ssize_t idle_ms_store(struct kobject *kobj, struct kobj_attribute *attr,
			     const char *buf, size_t count)
{
	unsigned int val;
	int ret = kstrtouint(buf, 0, &val);

	if (ret)
		return ret;
	mutex_lock(&fc.lock);
	fc.idle_ms = clamp_val(val, 100, 20000);
	mutex_unlock(&fc.lock);
	return count;
}

static ssize_t fps_thresholds_show(struct kobject *kobj,
				   struct kobj_attribute *attr, char *buf)
{
	return sysfs_emit(buf, "%u %u %u %u\n",
			  fc.thr[0], fc.thr[1], fc.thr[2], fc.thr[3]);
}

static ssize_t fps_thresholds_store(struct kobject *kobj,
				    struct kobj_attribute *attr,
				    const char *buf, size_t count)
{
	u32 t[FC_LEVELS - 1];
	int i;

	if (sscanf(buf, "%u %u %u %u", &t[0], &t[1], &t[2], &t[3]) != 4)
		return -EINVAL;
	for (i = 1; i < FC_LEVELS - 1; i++) {
		if (t[i] <= t[i - 1])
			return -EINVAL;		/* 必须严格递增 */
	}
	mutex_lock(&fc.lock);
	memcpy(fc.thr, t, sizeof(fc.thr));
	mutex_unlock(&fc.lock);
	return count;
}

static ssize_t freq_pct_show(struct kobject *kobj, struct kobj_attribute *attr,
			     char *buf)
{
	ssize_t off = 0;
	int c, l;

	for (c = 0; c < FC_MAX_CLUSTER; c++)
		for (l = 0; l < FC_LEVELS; l++)
			off += sysfs_emit_at(buf, off, "%d %d %u %u\n",
					     c, l, fc.pct_min[c][l],
					     fc.pct_max[c][l]);
	return off;
}

static ssize_t freq_pct_store(struct kobject *kobj, struct kobj_attribute *attr,
			      const char *buf, size_t count)
{
	const char *p = buf;
	u8 tmp_min[FC_MAX_CLUSTER][FC_LEVELS];
	u8 tmp_max[FC_MAX_CLUSTER][FC_LEVELS];
	int c, l, parsed = 0;

	memcpy(tmp_min, fc.pct_min, sizeof(tmp_min));
	memcpy(tmp_max, fc.pct_max, sizeof(tmp_max));

	while (*p) {
		unsigned int mn, mx;

		if (*p == '\n' || *p == ' ') {
			p++;
			continue;
		}
		if (sscanf(p, "%d %d %u %u", &c, &l, &mn, &mx) != 4)
			return -EINVAL;
		if (c < 0 || c >= FC_MAX_CLUSTER || l < 0 || l >= FC_LEVELS)
			return -EINVAL;
		if (mn > 100 || mx > 100)
			return -EINVAL;
		tmp_min[c][l] = mn;
		tmp_max[c][l] = mx;
		parsed++;
		/* 跳到行尾 */
		while (*p && *p != '\n')
			p++;
	}
	if (!parsed)
		return -EINVAL;

	mutex_lock(&fc.lock);
	memcpy(fc.pct_min, tmp_min, sizeof(tmp_min));
	memcpy(fc.pct_max, tmp_max, sizeof(tmp_max));
	if (fc.enabled && fc.force_level < 0)
		fc_set_level_locked(fc.level);	/* 立即按新表重算 */
	mutex_unlock(&fc.lock);
	return count;
}

static ssize_t level_show(struct kobject *kobj, struct kobj_attribute *attr,
			  char *buf)
{
	return sysfs_emit(buf, "%d %s\n", fc.level, fc_level_name[fc.level]);
}

static ssize_t force_level_show(struct kobject *kobj, struct kobj_attribute *attr,
				char *buf)
{
	return sysfs_emit(buf, "%d\n", fc.force_level);
}

static ssize_t force_level_store(struct kobject *kobj,
				 struct kobj_attribute *attr,
				 const char *buf, size_t count)
{
	int val, ret = kstrtoint(buf, 0, &val);

	if (ret)
		return ret;
	if (val < -1 || val >= FC_LEVELS)
		return -EINVAL;
	mutex_lock(&fc.lock);
	fc.force_level = val;
	if (fc.enabled)
		fc_set_level_locked(val < 0 ? FC_L_IDLE : val);
	mutex_unlock(&fc.lock);
	return count;
}

static ssize_t stats_show(struct kobject *kobj, struct kobj_attribute *attr,
			  char *buf)
{
	ssize_t off = 0;
	int i;

	mutex_lock(&fc.lock);
	off += sysfs_emit_at(buf, off, "enabled: %u\n", fc.enabled ? 1 : 0);
	off += sysfs_emit_at(buf, off, "level: %d (%s)\n", fc.level,
			     fc_level_name[fc.level]);
	off += sysfs_emit_at(buf, off, "force_level: %d\n", fc.force_level);
	off += sysfs_emit_at(buf, off, "last_fps: %u\n", fc.last_fps);
	off += sysfs_emit_at(buf, off, "last_frames: %u\n", fc.last_frames);
	off += sysfs_emit_at(buf, off, "last_window_ms: %u\n",
			     fc.last_elapsed_ms);
	off += sysfs_emit_at(buf, off, "last_max_gap_ms: %u\n",
			     fc.last_max_gap_ms);
	off += sysfs_emit_at(buf, off, "windows: %llu\n", fc.win_total);
	off += sysfs_emit_at(buf, off, "clusters: %d\n", fc.nclusters);
	for (i = 0; i < fc.nclusters; i++)
		off += sysfs_emit_at(buf, off, "cluster%d: cpu%u min %u max %u kHz\n",
				     i, fc.clusters[i].policy->cpu,
				     fc.applied_khz[i], fc.applied_max_khz[i]);
	mutex_unlock(&fc.lock);
	return off;
}

static ssize_t tick_store(struct kobject *kobj, struct kobj_attribute *attr,
			  const char *buf, size_t count)
{
	frame_cpufreq_notify_frame();
	return count;
}

static ssize_t source_show(struct kobject *kobj, struct kobj_attribute *attr,
			   char *buf)
{
#if IS_ENABLED(CONFIG_FRAME_CPUFREQ_DRM_HOOK)
	return sysfs_emit(buf, "drm+tick\n");
#else
	return sysfs_emit(buf, "manual+tick\n");
#endif
}

static struct kobj_attribute fc_attr_enable =
	__ATTR(enable, 0644, enable_show, enable_store);
static struct kobj_attribute fc_attr_window_ms =
	__ATTR(window_ms, 0644, window_ms_show, window_ms_store);
static struct kobj_attribute fc_attr_min_frames =
	__ATTR(min_frames, 0644, min_frames_show, min_frames_store);
static struct kobj_attribute fc_attr_stable =
	__ATTR(stable_windows, 0644, stable_windows_show, stable_windows_store);
static struct kobj_attribute fc_attr_idle_ms =
	__ATTR(idle_ms, 0644, idle_ms_show, idle_ms_store);
static struct kobj_attribute fc_attr_thr =
	__ATTR(fps_thresholds, 0644, fps_thresholds_show, fps_thresholds_store);
static struct kobj_attribute fc_attr_pct =
	__ATTR(freq_pct, 0644, freq_pct_show, freq_pct_store);
static struct kobj_attribute fc_attr_level =
	__ATTR(level, 0444, level_show, NULL);
static struct kobj_attribute fc_attr_force =
	__ATTR(force_level, 0644, force_level_show, force_level_store);
static struct kobj_attribute fc_attr_stats =
	__ATTR(stats, 0444, stats_show, NULL);
static struct kobj_attribute fc_attr_tick =
	__ATTR(tick, 0200, NULL, tick_store);
static struct kobj_attribute fc_attr_source =
	__ATTR(source, 0444, source_show, NULL);

static struct attribute *fc_attrs[] = {
	&fc_attr_enable.attr,
	&fc_attr_window_ms.attr,
	&fc_attr_min_frames.attr,
	&fc_attr_stable.attr,
	&fc_attr_idle_ms.attr,
	&fc_attr_thr.attr,
	&fc_attr_pct.attr,
	&fc_attr_level.attr,
	&fc_attr_force.attr,
	&fc_attr_stats.attr,
	&fc_attr_tick.attr,
	&fc_attr_source.attr,
	NULL,
};
ATTRIBUTE_GROUPS(fc);

/* ------------------------------------------------------- DRM tracepoint */

#if IS_ENABLED(CONFIG_FRAME_CPUFREQ_DRM_HOOK)
static void fc_drm_vblank_event_delivered(void *ignore, struct drm_file *file,
					  int crtc, unsigned int seq)
{
	frame_cpufreq_notify_frame();
}

/* 备用探针：drm_vblank_event 在事件发出时触发。
 * 与 delivered 同时存在时同一帧会触发两次，由 2ms 最小间隔去重。
 */
static void fc_drm_vblank_event(void *ignore, int crtc, unsigned int seq,
				ktime_t time, bool high_prec)
{
	frame_cpufreq_notify_frame();
}

static int fc_drm_hook_register(void)
{
	int ret;

	ret = register_trace_drm_vblank_event_delivered(
			fc_drm_vblank_event_delivered, NULL);
	if (!ret)
		pr_info("frame source: drm_vblank_event_delivered\n");
	else
		pr_warn("register drm_vblank_event_delivered failed (%d)\n", ret);

	if (!register_trace_drm_vblank_event(fc_drm_vblank_event, NULL))
		pr_info("frame source: drm_vblank_event (backup)\n");

	return ret;
}

static void fc_drm_hook_unregister(void)
{
	unregister_trace_drm_vblank_event(fc_drm_vblank_event, NULL);
	unregister_trace_drm_vblank_event_delivered(
			fc_drm_vblank_event_delivered, NULL);
	tracepoint_synchronize_unregister();
}
#else
static int fc_drm_hook_register(void) { return 0; }
static void fc_drm_hook_unregister(void) { }
#endif

/* --------------------------------------------------------------- init */

static int __init frame_cpufreq_setup(void)
{
	int c, l, ret;

	spin_lock_init(&fc.stat_lock);
	mutex_init(&fc.lock);
	INIT_WORK(&fc.apply_work, fc_apply_work);
	INIT_WORK(&fc.rescan_work, fc_rescan_work);
	INIT_DELAYED_WORK(&fc.idle_work, fc_idle_work);

	fc.enabled = true;
	fc.window_ms = FC_DEF_WINDOW_MS;
	fc.min_frames = FC_DEF_MIN_FRAMES;
	fc.stable_windows = FC_DEF_STABLE;
	fc.idle_ms = FC_DEF_IDLE_MS;
	fc.level = FC_L_IDLE;
	fc.candidate = FC_L_IDLE;
	fc.force_level = -1;
	fc.thr[0] = 26;		/* >=26  -> 30 档 */
	fc.thr[1] = 50;		/* >=50  -> 60 档 */
	fc.thr[2] = 80;		/* >=80  -> 90 档 */
	fc.thr[3] = 110;	/* >=110 -> 120 档 */

	for (c = 0; c < FC_MAX_CLUSTER; c++)
		for (l = 0; l < FC_LEVELS; l++) {
			fc.pct_min[c][l] = fc_def_pct[c][l][0];
			fc.pct_max[c][l] = fc_def_pct[c][l][1];
		}

	fc_wq = alloc_workqueue("frame_cpufreq", WQ_UNBOUND | WQ_HIGHPRI, 0);
	if (!fc_wq)
		return -ENOMEM;

	fc.kobj = kobject_create_and_add("frame_cpufreq", kernel_kobj);
	if (!fc.kobj) {
		ret = -ENOMEM;
		goto err_wq;
	}
	ret = sysfs_create_groups(fc.kobj, fc_groups);
	if (ret)
		goto err_kobj;

	fc.cpufreq_nb.notifier_call = fc_cpufreq_notifier;
	ret = cpufreq_register_notifier(&fc.cpufreq_nb,
					CPUFREQ_POLICY_NOTIFIER);
	if (ret)
		goto err_sysfs;

	/* 首次绑定已有 policy（同步做，避免开机阶段漏帧） */
	fc_rescan_work(&fc.rescan_work);

	fc_drm_hook_register();

	if (fc.enabled)
		schedule_delayed_work(&fc.idle_work,
				      msecs_to_jiffies(fc.idle_ms));

	pr_info("ready: window %ums, min_frames %u, stable %u, thr %u/%u/%u/%u\n",
		fc.window_ms, fc.min_frames, fc.stable_windows,
		fc.thr[0], fc.thr[1], fc.thr[2], fc.thr[3]);
	return 0;

err_sysfs:
	sysfs_remove_groups(fc.kobj, fc_groups);
err_kobj:
	kobject_put(fc.kobj);
err_wq:
	destroy_workqueue(fc_wq);
	return ret;
}

static void __exit frame_cpufreq_teardown(void)
{
	fc_drm_hook_unregister();
	cpufreq_unregister_notifier(&fc.cpufreq_nb, CPUFREQ_POLICY_NOTIFIER);
	cancel_work_sync(&fc.rescan_work);
	cancel_work_sync(&fc.apply_work);
	cancel_delayed_work_sync(&fc.idle_work);

	mutex_lock(&fc.lock);
	fc.enabled = false;
	fc_release_all_locked();
	while (fc.nclusters)
		fc_cluster_drop_locked(fc.nclusters - 1);
	mutex_unlock(&fc.lock);

	sysfs_remove_groups(fc.kobj, fc_groups);
	kobject_put(fc.kobj);
	destroy_workqueue(fc_wq);
}

module_init(frame_cpufreq_setup);
module_exit(frame_cpufreq_teardown);

MODULE_LICENSE("GPL");
MODULE_AUTHOR("for Xiaomi SM8850 / kernel 6.12");
MODULE_DESCRIPTION("Frame-rate driven CPU frequency policy (120/90/60/30)");
