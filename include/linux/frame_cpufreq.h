/* SPDX-License-Identifier: GPL-2.0-only */
/*
 * frame_cpufreq - 帧率分档 CPU 调频
 *
 * 显示驱动如果想给最准的帧信号，在自己"一帧提交完成"的位置调用
 * frame_cpufreq_notify_frame()（每次真实呈现一帧调用一次）。
 * 不调用也没关系：默认已挂 DRM 的 drm_vblank_event_delivered tracepoint。
 */
#ifndef _LINUX_FRAME_CPUFREQ_H
#define _LINUX_FRAME_CPUFREQ_H

#ifdef CONFIG_FRAME_CPUFREQ
void frame_cpufreq_notify_frame(void);
#else
static inline void frame_cpufreq_notify_frame(void) { }
#endif

#endif /* _LINUX_FRAME_CPUFREQ_H */
