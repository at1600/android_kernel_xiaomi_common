// SPDX-License-Identifier: GPL-2.0-only
/*
 * Copyright (c) 2025, Qualcomm Innovation Center, Inc. All rights reserved.
 */

#include <linux/kernel.h>
#include <linux/cpufreq.h>
#include <linux/pm_qos.h>
#include <linux/delay.h>
#include <linux/string.h>
#include <linux/module.h>

/*
 * HWID 兜底
 * ---------
 * 官方版这一行是：#include "../../../drivers/misc/hwid/hwid.h"
 * 该头文件属于私有 soc-repo（drivers/misc/hwid/），本树里没有，
 * 所以 MIDPOINT_USE_REAL_HWID=0 时用下面的占位实现：
 *   - HARDWARE_PROJECT_* 给 0xFFFx，绝不会命中 hardware_projects_freq[]
 *   - get_hw_version_platform() 恒返回 0，即"未知项目"
 * 结果是 midpoint 保持默认 1.9GHz，不做机型特调，与原逻辑行为一致。
 * 拿到真实 hwid.h 后把下面这个宏改成 1 即可，其余代码不用动。
 */
#define MIDPOINT_USE_REAL_HWID	0

#if MIDPOINT_USE_REAL_HWID
#include "../../../drivers/misc/hwid/hwid.h"
#else
#ifndef HARDWARE_PROJECT_P1
#define HARDWARE_PROJECT_P1	0xFFF1
#endif
#ifndef HARDWARE_PROJECT_P11U
#define HARDWARE_PROJECT_P11U	0xFFF2
#endif
#ifndef HARDWARE_PROJECT_P2
#define HARDWARE_PROJECT_P2	0xFFF3
#endif
#ifndef HARDWARE_PROJECT_P3
#define HARDWARE_PROJECT_P3	0xFFF4
#endif
#ifndef HARDWARE_PROJECT_Q200
#define HARDWARE_PROJECT_Q200	0xFFF5
#endif

static inline uint32_t get_hw_version_platform(void)
{
	return 0;
}
#endif /* MIDPOINT_USE_REAL_HWID */

#define NO_TIMEOUT -1U
#define MIDPOINT_DEFAULT_QOS_TIMEOUT_MS 10000U
/*
 * 原版等 cpufreq policy、以及 freq_qos_add_request 失败时是无界循环，
 * 只要一直失败就会把启动线程永久卡在 msleep(500) 里（开机黑屏/卡死）。
 * 这里给出上限，超了就放弃该 CPU/整个流程并打日志。
 */
#define MIDPOINT_MAX_RETRY 10

static int midpoint_freq = 1900000;
static int qos_timeout_ms = NO_TIMEOUT;

struct project_freq_pair {
	uint32_t project_id;
	int freq;
};

static struct project_freq_pair hardware_projects_freq[] = {
	{HARDWARE_PROJECT_P2, 2500000},
	{HARDWARE_PROJECT_P3, 2500000},
	{HARDWARE_PROJECT_Q200, 2500000},
	{HARDWARE_PROJECT_P1, 2500000},
	{HARDWARE_PROJECT_P11U, 2500000},
};

module_param(midpoint_freq, int, 0400);
module_param(qos_timeout_ms, int, 0400);

static DEFINE_PER_CPU(struct freq_qos_request, qos_max_req);
static DEFINE_PER_CPU(struct freq_qos_request, qos_min_req);
static struct delayed_work qos_remove_work;

static void midpoint_qos_remove(void)
{
	struct freq_qos_request *req;
	int cpu;

	/*
	 * 原版只撤了 min 请求，max 请求（上限 1.9GHz）永远留在那里，
	 * 超时后 CPU 仍被压在 1.9GHz 上不去。这里 max / min 一起撤。
	 */
	for_each_possible_cpu(cpu) {
		req = &per_cpu(qos_max_req, cpu);
		if (req->qos)
			freq_qos_remove_request(req);

		req = &per_cpu(qos_min_req, cpu);
		if (req->qos)
			freq_qos_remove_request(req);
	}

	pr_info("Removed midpoint max/min qos.\n");
}

static void midpoint_qos_remove_work(struct work_struct *work)
{
	midpoint_qos_remove();
}

void midpoint_init(void)
{
	struct cpufreq_policy *policy;
	struct freq_qos_request *req;
	uint32_t hw_platform_ver;
	int cpu, i, ret, tries;

	/* Distinguish projects */
	hw_platform_ver = get_hw_version_platform();
	pr_info("%s: This hardware is 0x%x, midpoint is loading...\n",
		__func__, hw_platform_ver);

	for (i = 0; i < ARRAY_SIZE(hardware_projects_freq); i++) {
		if (hw_platform_ver == hardware_projects_freq[i].project_id) {
			midpoint_freq = hardware_projects_freq[i].freq;
			pr_info("%s: It's hardware: 0x%x, midpoint freq = %d\n",
				__func__, hw_platform_ver, midpoint_freq);
			break;
		}
	}

	for_each_possible_cpu(cpu) {
		/* 等 policy / governor 就绪，最多 MIDPOINT_MAX_RETRY 次 */
		policy = NULL;
		for (tries = 0; tries < MIDPOINT_MAX_RETRY; tries++) {
			policy = cpufreq_cpu_get(cpu);
			if (policy && policy->governor &&
			    policy->governor->name[0])
				break;

			if (policy) {
				cpufreq_cpu_put(policy);
				policy = NULL;
			}
			pr_err("%s: Cpufreq policy not ready for cpu %d\n",
			       __func__, cpu);
			msleep(500);
		}

		if (!policy) {
			pr_err("%s: give up cpu %d, cpufreq policy not found\n",
			       __func__, cpu);
			continue;
		}

		if (strcmp(policy->governor->name, "powersave")) {
			pr_err("%s: It's normal boot for cpu %d, skip midpoint\n",
			       __func__, cpu);
			cpufreq_cpu_put(policy);
			return;
		}

		pr_err("%s: Cpufreq policy is powersave for cpu %d\n",
		       __func__, cpu);

		req = &per_cpu(qos_max_req, cpu);
		ret = -EAGAIN;
		for (tries = 0; tries < MIDPOINT_MAX_RETRY; tries++) {
			ret = freq_qos_add_request(&policy->constraints, req,
						   FREQ_QOS_MAX, midpoint_freq);
			if (ret >= 0)
				break;
			pr_err("%s: set max freq on cpu %d failed, ret=%d\n",
			       __func__, cpu, ret);
			msleep(500);
		}
		if (ret < 0) {
			pr_err("%s: give up max qos on cpu %d\n", __func__, cpu);
			cpufreq_cpu_put(policy);
			continue;
		}

		req = &per_cpu(qos_min_req, cpu);
		ret = -EAGAIN;
		for (tries = 0; tries < MIDPOINT_MAX_RETRY; tries++) {
			ret = freq_qos_add_request(&policy->constraints, req,
						   FREQ_QOS_MIN, midpoint_freq);
			if (ret >= 0)
				break;
			pr_err("%s: set min freq on cpu %d failed, ret=%d\n",
			       __func__, cpu, ret);
			msleep(500);
		}
		if (ret < 0) {
			pr_err("%s: give up min qos on cpu %d\n", __func__, cpu);
			cpufreq_cpu_put(policy);
			continue;
		}

		cpufreq_cpu_put(policy);
		pr_err("%s: Put midpoint freq = %d on cpu = %d\n",
		       __func__, midpoint_freq, cpu);
	}

	if (qos_timeout_ms != NO_TIMEOUT) {
		INIT_DELAYED_WORK(&qos_remove_work, midpoint_qos_remove_work);
		schedule_delayed_work(&qos_remove_work,
				      msecs_to_jiffies(qos_timeout_ms));
	}

	pr_info("Added midpoint qos with freq = %d qos_timeout_ms=%d.\n",
		midpoint_freq, qos_timeout_ms);
}
