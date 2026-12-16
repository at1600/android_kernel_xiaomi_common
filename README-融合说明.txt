小米 17 系列 OSS 内核 · 三支融合树
=====================================

融合时间：2026-12-15
来源：MiCode/Xiaomi_Kernel_OpenSource
  byron-w-oss     3d7aea9f   2026-12-12 20:52   小米 17 Max
  nezha-w-oss     823bd8f9   2026-12-12 18:39   小米 17 Ultra
  popsicle-w-oss  45705be1   2026-03-09 16:04   小米 17 / 17 Pro / 17 Pro Max

融合结果：2459 个条目（含 17 个符号链接），顶层目录 xiaomi-17-merged/


一、融合规则
------------
基底取 nezha（2384 个）：三支里 tip 最新（12-12）、target 列表最全
（nezha 分支的 target_variants.bzl 同时映射 pandora、popsicle、pudding、
myron、nezha），文件数居中偏上。

  并集 2459 = 2299（三支内容完全一致）
            + 75（有冲突，取 nezha 版）
            + 75（byron 独有，全部并入）
            + 10（nezha 独有，本来就在）
            + 0（popsicle 独有，没有）

popsicle 分支贡献 0 个独有文件 —— 它是 2026-03 的老快照，
它有的文件 nezha 全有。


二、75 个冲突文件：一律取 nezha 版
-----------------------------------
判定方法：同名文件在三支里 md5 不同。

为什么取 nezha：三支本质是同一份代码在三个时间点的快照，冲突全部是
小幅增量（行级 diff 相似度普遍 0.95~1.00），nezha 的 tip 最新、
改动最完整。全清单：

配置类（12）
  BUILD.bazel                 Kconfig.msm            build.targets
  target_variants.bzl         kleaf-scripts/techpack_modules.bzl
  kleaf-scripts/modules_unprotected.bzl   kleaf-scripts/targets/sun.bzl
  configs/canoe_consolidate.bzl           configs/canoe_perf.bzl
  configs/pandora_consolidate.bzl         configs/pandora_perf.bzl
  configs/popsicle_consolidate.bzl        configs/popsicle_perf.bzl
  configs/pudding_consolidate.bzl         configs/pudding_perf.bzl

机型模块清单（6）
  modules-lists/modules.list.msm.{canoe,myron,nezha,pandora,popsicle,pudding}

WALT / 调度（13）—— 和你当前在修的 WALT 直接相关
  include/linux/sched/walt.h
  kernel/sched/walt/{Kconfig,core_ctl.c,cpufreq_walt.c,input-boost.c,
                     smart_freq.c,sysctl.c,walt.c,walt.h,walt_cfs.c,
                     walt_config.c,walt_lb.c,walt_rt.c}

小米私有驱动（8）
  drivers/xiaomi/Kconfig            drivers/xiaomi/BUILD.bazel
  drivers/xiaomi/memcheck/{BUILD.bazel,memcheck_mod.c,memcheck_process_mem.c}
  drivers/xiaomi/mi_kernel_monitor/internal.h
  drivers/xiaomi/mi_kernel_monitor/locking/waitlock.c
  drivers/xiaomi/mi_kernel_monitor/mm/mem.c

高通 / 硬件驱动（35）
  drivers/block/zram/zram_drv.c          drivers/clk/qcom/gcc-canoe.c
  drivers/dma-buf/heaps/qcom_dma_heap.c  .../qcom_sg_ops.c  .../qcom_system_heap.c
  drivers/dma/qcom/msm_gpi.c             drivers/i2c/busses/i2c-msm-geni.c
  drivers/input/fingerprint/mi_fp/{fp_driver.c,fp_platform.c}
  drivers/input/misc/BUILD.bazel         .../cs40l26_haptic/cs40l26.c
  drivers/input/misc/qcom-hv-haptics.c   drivers/leds/leds-qti-flash.c
  drivers/misc/{BUILD.bazel,Kconfig}     drivers/remoteproc/qcom_q6v5_pas.c
  drivers/rpmsg/qcom_glink_native.c      drivers/rsmc/x801/{rsmc_device,rsmc_spi}_x801.c
  drivers/soc/qcom/dcvs/{dcvs.c,memlat.c}
  drivers/soc/qcom/{pmic-pon-log.c,wcd939x-i2c.c}
  drivers/thermal/qcom/Kconfig           drivers/ufs/host/BUILD.bazel
  drivers/usb/dwc3/{BUILD.bazel,dwc3-msm-core.c}
  drivers/usb/phy/phy-msm-m31-eusb2.c    drivers/usb/repeater/{BUILD.bazel,repeater-qti-pmic-eusb2.c}
  sound/usb/usb_audio_qmi_svc.c

差异最大（值得单独看）的 4 个：
  drivers/rsmc/x801/rsmc_device_x801.c    byron 1651 行 / nezha 1919 行
        → nezha 多 268 行，是图传 is_pic_mode 那套，功能更全，取 nezha
  drivers/usb/repeater/repeater-qti-pmic-eusb2.c   byron 587 / nezha 820 / pops 605
        → nezha 最全，取 nezha
  configs/pandora_perf.bzl    nezha 12 行 / popsicle 10 行 / byron 无
        → 你的机型 17 Pro 就是 pandora，nezha 版反倒比 17 Pro 专属分支更全
  modules-lists/modules.list.msm.pandora   byron 20 行 / nezha 4 行 / popsicle 2 行
        → byron 那 20 行不可信（见第四节），取 nezha


三、byron 独有的 75 个：全部并入
---------------------------------
这些只在一个分支存在，没有冲突，按"留下无影响的"全留。

真代码模块（9 个，含源码）
  drivers/misc/iorap2/           19 文件  启动加速预读
  drivers/ntn/                   6 文件   天通卫星 p1 + et5907mv/hl7603 regulator
                                          + gpio-tiantong-dxs702
  drivers/rfchip/                7 文件   射频芯片 gpio-mi-t1 + jtag
  drivers/xiaomi/cpq/            3 文件
  drivers/xiaomi/fault_report/   3 文件
  drivers/xiaomi/kshrink_slabd/  3 文件
  drivers/xiaomi/mi_wq_dynamic_priority/  4 文件
  drivers/xiaomi/scene_swappiness/        3 文件
  mm/dynamic_readahead/          3 文件
  drivers/xiaomi/memcheck/wq_lockup_cf_report.{c,h}   2 文件（仅此两文件，其余 memcheck 三支都有）

byron 专属配置 / 构建文件
  build.config.msm.byron         configs/byron_consolidate.bzl
  configs/byron_perf.bzl         kleaf-scripts/targets/byron.bzl
  modules-lists/modules.list.msm.byron
  modules-lists/modules.systemdlkm_blocklist.msm.{byron,pecan,pixiu}
  modules-lists/modules.vendor_blocklist.msm.{byron,pecan,pixiu}
  modules-lists/modules.list.msm.{pecan,pixiu}

OWNERS（9 个，纯元数据，无害）
  根 OWNERS、drivers/power/supply、drivers/rsmc、drivers/thermal、
  drivers/ufs、drivers/usb、include/linux/sched、kernel/sched/walt、
  sound/usb

⚠ 这 9 个代码模块在 nezha 树里是"孤儿"：源码在，但 drivers/Kconfig、
drivers/Makefile、drivers/xiaomi/Kconfig 这些接线点用的是 nezha 版，
里面的 `source` / `obj-y` 没有指向它们。Kleaf 侧同理，模块清单里也没有。
所以它们不参与构建 —— 想让它们生效得自己补接线。


四、一个必须知道的事实：byron 污染了全部机型清单
-------------------------------------------------
byron 分支把 pandora / nezha / myron / popsicle / pudding 的
modules.list 全填成了它自己那套完整模块表（20~23 行，含 kshrink_slabd、
dynamic_readahead、cpq、fault_report、millet_*、unfairmem、scene_swappiness）。

而 nezha 分支里这些机型清单只有 4 行，popsicle 分支更少（2 行）。

对照三支可以确认：byron 那份是"复制自己机型清单到所有 target"的产物，
不是真实的机型差异。所以融合时统一取 nezha 版，不采用 byron 的清单。
如果你的目的是让 17 Pro 的 Kleaf 构建带上 kshrink_slabd / cpq /
fault_report 这些模块，需要自己往 modules.list.msm.pandora 里加，
不要照抄 byron 那 20 行。


五、BUILD.bazel：除根目录外全部改名
------------------------------------
按要求：根目录以外的所有 modules.bzl → BUILD.bazel。

  BUILD.bazel 共 151 个
    · 150 个是改名来的（原 modules.bzl，内容是小米的 register_modules 形式）
    · 1 个是根目录原生文件（344 行，ddk 顶层规则，tiny 无关）
  modules.bzl 只剩 1 个：根目录 ./modules.bzl（原样保留）
  另有 2 个复合名文件未动：kleaf-scripts/techpack_modules.bzl、qcom_modules.bzl
  （名字不是纯 modules.bzl，属于 Kleaf 顶层的另一个注册入口）

改名后文件内容一字未改，仍是：
    def register_modules(registry):
        registry.register(name = ..., out = ..., config = ..., srcs = [...])

语义上的代价，三点：
1) 这不是 Bazel 规则（没有 ddk_module / kernel_module），Bazel 把它当包
   载入只会得到空包，不报错、也不产生目标。
2) 根 modules.bzl 里 load(":drivers/modules.bzl", ...) 这类路径已经指不到
   文件了（子目录都改名了）。保留它是为了让原始注册链有个参照。
3) make（Kbuild）根本不读 BUILD.bazel / modules.bzl，所以这层改名
   对 make 编译零影响。


六、这份树怎么用
-----------------
· 它不是完整内核树：没有 drivers/Kconfig、drivers/Makefile、mm/Kconfig
  （这些在 soc-repo 基树里），不能单独 make。
· 当"官方源码参照物"用：查某个驱动在官方是什么样、做 diff、抄文件。
· 往自己的 android_kernel_xiaomi_common（6.12）里搬代码时，注意 6.11 vs 6.12
  的 API 差异，WALT 那一层尤其明显（你 12.15 分支的 walt 已经比官方更新）。
· 17 个符号链接按链接保存，未解引用（arch/arm64/boot/dts/vendor、
  scripts/dtc/include-prefixes/* 等）。Windows 资源管理器会解成文本文件，
  用 7-Zip 或 WSL。
