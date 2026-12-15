# 让内部 include 的 "pub/x.h"/"uapi/y.h" 能解析
ccflags-y += -I$(srctree)/drivers/xiaomi/mi_kernel_monitor -I$(src)
# SPDX-License-Identifier: GPL-2.0+
# Copyright (C) 2024 Xiaomi Ltd. All rights reserved.

LINUXINCLUDE += -I$(srctree)/

obj-y += mi_locking.o

mi_locking-y += locking_main.o
mi_locking-y += holdlock.o
mi_locking-y += holdlock_proc.o
mi_locking-y += waitlock.o
mi_locking-y += waitlock_sort.o