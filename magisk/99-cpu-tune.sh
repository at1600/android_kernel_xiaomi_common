#!/system/bin/sh
# Magisk: 放到 /data/adb/service.d/99-cpu-tune.sh  然后 chmod 755
# 放到 /data/adb/modules/<模块>/service.sh 亦可
MODDIR=${0%/*}
TUNE=/data/local/tmp/cpu-tune.sh

# 如果还没把 cpu-tune.sh 拷到 /data/local/tmp，就内联做最小化处理
sleep 25   # 等系统起来、PowerHAL 完成首轮写频

if [ -f "$TUNE" ]; then
  sh "$TUNE" normal
else
  for p in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] || continue
    F=$(cat "$p/scaling_available_frequencies" 2>/dev/null | tr ' ' '\n' | sort -n)
    [ -z "$F" ] && continue
    LOW=$(echo "$F" | head -1)
    echo "$LOW" > "$p/scaling_min_freq" 2>/dev/null
  done
fi
