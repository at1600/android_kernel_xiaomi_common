# SPDX-License-Identifier: GPL-2.0
#
# WALT (Window Assisted Load Tracking) —— 小米/高通调度特性
#
# 关键点：
# 1) 必须加 -I$(srctree)，因为本目录源码里有
#       #include "kernel/sched/sched.h"
#       #include "drivers/android/binder_internal.h"
#    这类从仓库根算起的路径（Kleaf 的 modules.bzl 里是用 includes 字段实现的，
#    Kbuild 下必须靠 ccflags 显式给）。
# 2) 本目录源码内部有 #include "walt.h" / "trace.h" 之类，需要 -I$(src)。
# 3) 用 obj-$(CONFIG_SCHED_WALT) 编译进 vmlinux（不是 .ko）：
#    调度核心 fair.c / core.c 里会直接调用 set_next_entity()、__migrate_task()
#    以及 walt 提供的非 static 符号，编成模块会链接失败。

ccflags-y += -I$(srctree) -I$(srctree)/kernel/sched/walt

# 主模块：等价于官方 modules.bzl 里的 sched-walt
obj-$(CONFIG_SCHED_WALT) += sched-walt.o
sched-walt-y := \
	walt.o \
	boost.o \
	sched_avg.o \
	walt_halt.o \
	core_ctl.o \
	trace.o \
	input-boost.o \
	sysctl.o \
	cpufreq_walt.o \
	fixup.o \
	walt_lb.o \
	walt_rt.o \
	walt_cfs.o \
	walt_tp.o \
	walt_config.o \
	voter.o \
	walt_cpufreq_cycle_cntr_driver.o \
	walt_gclk_cycle_counter_driver.o \
	walt_cycles.o \
	debugfs.o \
	pipeline.o \
	smart_freq.o \
	walt_storage_lb.o \
	mvp_locking.o

# 条件成员（对应 modules.bzl 的 conditional_srcs）
sched-walt-$(CONFIG_SCHED_WALT_STATS) += sysctl_walt_stats.o
#sched-walt-$(CONFIG_SCHED_WALT_MIDPOINT) += midpoint.o

# WALT debug（preempt/irq 长延迟检测），独立开关，默认不编
obj-$(CONFIG_SCHED_WALT_DEBUG) += sched-walt-debug.o
sched-walt-debug-y := walt_debug.o preemptirq_long.o
