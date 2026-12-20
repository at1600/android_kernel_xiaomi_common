# SPDX-License-Identifier: GPL-2.0
#
# 原树缺这个顶层 Makefile：drivers/powerinsight/ 只有 Kconfig 和三个子目录，
# 一旦 drivers/Makefile 里写 obj-y += powerinsight/，Kbuild 会直接报
#   drivers/powerinsight/Makefile: No such file or directory
# 所以补这一个文件。子目录各自的 Makefile 用 obj-y，配置项只在上层生效。

obj-$(CONFIG_POWERINSIGHT)		+= common/
obj-$(CONFIG_POWERINSIGHT_GPU_OPP_STATS)	+= gpu_stats/
obj-$(CONFIG_POWERINSIGHT_GPU_FREQ_STATS)	+= gpu_freq_stats/
