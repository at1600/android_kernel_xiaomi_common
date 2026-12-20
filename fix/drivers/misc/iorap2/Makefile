# SPDX-License-Identifier: GPL-2.0
#
# 两处修正：
# 1) 原来的 lb-$(CONFIG_MI_IORAP) += xxx.o 是无效写法：lb 不是任何目标对象，
#    Kbuild 会当成"给 lb 加成员"，而 lb 永远不会被链接，等于所有 .o 都不编。
#    复合对象必须叫 iorap2-y（和 obj-$(CONFIG_MI_IORAP) += iorap2.o 对应）。
# 2) pte_hot_preread.c 里是 #include <mm/swap.h>（6.12 的 read_swap_cache_async
#    原型只在这个内部头里），而 mm/ 不在默认头路径内，必须显式 -I$(srctree)。
#    否则要么"mm/swap.h: No such file"，要么退化成隐式声明（返回 int 被赋给
#    struct folio *，arm64 上指针被截断）。

ccflags-y += -I$(srctree)

obj-$(CONFIG_MI_IORAP) += iorap2.o

iorap2-y += launch_boost_com.o
iorap2-y += launch_boost.o
iorap2-y += launch_boost_collect.o
iorap2-y += launch_boost_preread.o
iorap2-y += launch_boost_clear.o
iorap2-y += launch_boost_flush.o
iorap2-y += launch_boost_dbg.o
iorap2-y += pte_hot_preread.o
