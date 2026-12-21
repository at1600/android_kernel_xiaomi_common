# SPDX-License-Identifier: GPL-2.0
#
# iorap2 / launch-boost —— 小米 vendor 模块
#
# 原文件有两个硬伤：
#   1) 成员行用了 "lb-$(CONFIG_MI_IORAP) +=" 前缀。Kbuild 只认 <目标名>-y / -objs / -m，
#      "lb-" 不是任何目标，这 8 行被完全忽略，模块永远是个空壳。
#   2) obj 行挂的是 iorap2.o，但本目录里没有 iorap2.c，所以一旦真进构建，
#      会直接报 "No rule to make target 'iorap2.o'"。
#
# 这里改成标准的多文件模块写法：iorap2-y 收集成员，iorap2.o 由 kbuild 自动链接生成。
#
# 注意：CONFIG_MI_IORAP 目前没有 Kconfig 入口（drivers/misc/Kconfig 里没有
# source 本目录的 Kconfig），因此这个模块默认不会被编译；真要启用，还需要同时补齐
# mm/dynamic_readahead 等 vendor 侧补丁，否则 pte_hot_preread.c 里的
# #include <mm/swap.h>、launch_boost 里的 cgroup->kn 私有访问会编不过。
# 详见审查报告第 4 节。

obj-$(CONFIG_MI_IORAP) += iorap2.o

iorap2-y := \
	launch_boost_com.o \
	launch_boost.o \
	launch_boost_collect.o \
	launch_boost_preread.o \
	launch_boost_clear.o \
	launch_boost_flush.o \
	launch_boost_dbg.o \
	pte_hot_preread.o
