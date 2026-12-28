#!/system/bin/sh
# CPU 调频调速器（运行时生效，不需要重编译）
#   sh cpu-tune.sh status          看当前状态
#   sh cpu-tune.sh eco             省电（min 拉到最低，max 封到约 60% 档）
#   sh cpu-tune.sh normal          平衡（min 拉最低，max 封到次高档）
#   sh cpu-tune.sh game            游戏（max 放开，min 抬到中档）
#   sh cpu-tune.sh restore         恢复原状（重启即恢复，此脚本仅作显式还原）
#
# 温度曲线由 DTS 管（重编译生效），本脚本只管频率上下限 + WALT boost

set -u
LOG=/data/local/tmp/cpu-tune.log

say(){ echo "$@" | tee -a $LOG; }

list_policies(){
  for p in /sys/devices/system/cpu/cpufreq/policy*; do
    [ -d "$p" ] && echo "$p"
  done
}

# 取可用频率表（升序），返回空格分隔
avail_freqs(){
  local p="$1" f
  f=$(cat "$p/scaling_available_frequencies" 2>/dev/null)
  [ -z "$f" ] && f=$(cat "$p/scaling_boost_frequencies" 2>/dev/null)
  [ -z "$f" ] && return 1
  echo "$f" | tr ' ' '\n' | sort -n | tr '\n' ' ' | sed 's/ $//'
}

pick(){
  # pick "表" 序号(0起,-1=最后)
  set -- $1
  local n=$#
  local idx=$2
  [ "$idx" -lt 0 ] && idx=$((n + idx))
  [ "$idx" -lt 0 ] && idx=0
  [ "$idx" -ge "$n" ] && idx=$((n - 1))
  eval echo \${$((idx + 1))}
}

do_apply(){
  MODE="$1"
  say "=== cpu-tune $MODE ($(date)) ==="
  for p in $(list_policies); do
    cpu=$(basename "$p" | sed 's/policy//')
    FREQS=$(avail_freqs "$p") || { say "  policy$cpu: 无频率表，跳过"; continue; }
    N=$(echo "$FREQS" | wc -w)
    LOW=$(pick "$FREQS" 0)
    HIGH=$(pick "$FREQS" -1)
    SEC=$(pick "$FREQS" -2)
    MID=$(pick "$FREQS" $((N / 2)))
    P60=$(pick "$FREQS" $((N * 6 / 10)))

    case "$MODE" in
      eco)    MIN=$LOW;  MAX=$P60 ;;
      normal) MIN=$LOW;  MAX=$SEC ;;
      game)   MIN=$MID;  MAX=$HIGH ;;
      *)      say "未知模式 $MODE"; return 1 ;;
    esac

    # 顺序很重要：先抬 max 再降 min，避免 min>max 被拒
    echo "$MAX" > "$p/scaling_max_freq" 2>/dev/null
    echo "$MIN" > "$p/scaling_min_freq" 2>/dev/null
    # 同时写 cpuinfo_min/max 兜底
    say "  policy$cpu (${N}档): min=$(cat $p/scaling_min_freq 2>/dev/null) max=$(cat $p/scaling_max_freq 2>/dev/null)  档位 $LOW..$HIGH"
  done

  # WALT 侧：降触摸 boost，避免每次摸屏都把大核顶到最高
  if [ -d /proc/sys/walt/input_boost ]; then
    for f in input_touch_boost_freq input_powerkey_boost_freq input_volkey_boost_freq; do
      v=$(cat /proc/sys/walt/input_boost/$f 2>/dev/null)
      if [ -n "${v:-}" ] && [ "$v" -gt 0 ] 2>/dev/null; then
        nv=$((v * 7 / 10))
        echo "$nv" > /proc/sys/walt/input_boost/$f 2>/dev/null && say "  walt/$f: $v -> $nv"
      fi
    done
    for f in input_touch_boost_ms input_powerkey_boost_ms input_volkey_boost_ms; do
      v=$(cat /proc/sys/walt/input_boost/$f 2>/dev/null)
      if [ -n "${v:-}" ] && [ "$v" -gt 100 ] 2>/dev/null; then
        echo 100 > /proc/sys/walt/input_boost/$f 2>/dev/null && say "  walt/$f: $v -> 100"
      fi
    done
  fi

  # sched_boost 关掉（它会把任务全塞大核）
  [ -f /proc/sys/walt/sched_boost ] && echo 0 > /proc/sys/walt/sched_boost 2>/dev/null && say "  walt/sched_boost = 0"

  say "完成。"
}

do_status(){
  say "=== CPU 状态 ($(date)) ==="
  for p in $(list_policies); do
    cpu=$(basename "$p" | sed 's/policy//')
    FREQS=$(avail_freqs "$p") || continue
    say "  policy$cpu: cur=$(cat $p/scaling_cur_freq 2>/dev/null) min=$(cat $p/scaling_min_freq 2>/dev/null) max=$(cat $p/scaling_max_freq 2>/dev/null) gov=$(cat $p/scaling_governor 2>/dev/null)"
    say "           档位: $FREQS"
  done
  say "--- 温度 (thermal zone) ---"
  for z in /sys/class/thermal/thermal_zone*; do
    [ -r "$z/temp" ] || continue
    t=$(cat "$z/temp" 2>/dev/null)
    [ -z "$t" ] && continue
    t=$((t / 1000))
    [ "$t" -lt 30000 ] && [ "$t" -gt -30000 ] && printf "  %-24s %s℃\n" "$(cat $z/type 2>/dev/null)" "$t" | tee -a $LOG
  done
  if [ -d /proc/sys/walt/input_boost ]; then
    say "--- walt/input_boost ---"
    for f in input_touch_boost_freq input_touch_boost_ms; do
      say "  $f = $(cat /proc/sys/walt/input_boost/$f 2>/dev/null)"
    done
  fi
}

case "${1:-status}" in
  status|-s) do_status ;;
  eco|normal|game) do_apply "$1" ;;
  restore|-r)
    say "重启后即恢复内核默认值；这里做一次立即还原"
    for p in $(list_policies); do
      FREQS=$(avail_freqs "$p") || continue
      echo "$(pick "$FREQS" -1)" > "$p/scaling_max_freq" 2>/dev/null
      echo "$(pick "$FREQS" 0)"  > "$p/scaling_min_freq" 2>/dev/null
    done
    say "已放开频率上下限"
    ;;
  *) echo "用法: $0 {status|eco|normal|game|restore}"; exit 1 ;;
esac
