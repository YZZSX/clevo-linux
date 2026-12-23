#!/usr/bin/env bash
# probe-clevo.sh —— 只读自检：这台 Clevo 上，手册里那几项功能到底能不能接上 Linux。
# 不写任何东西，不加载模块（modprobe 的部分只打印命令，你自己确认后再跑）。
set +e

say() { printf '\n\033[1m== %s\033[0m\n' "$1"; }
ok()  { printf '  [OK]   %s\n' "$1"; }
no()  { printf '  [--]   %s\n' "$1"; }
warn(){ printf '  [!!]   %s\n' "$1"; }

say "机型 / BIOS"
for f in sys_vendor product_name product_version board_name board_vendor bios_version bios_date; do
  v=$(cat "/sys/class/dmi/id/$f" 2>/dev/null)
  printf '  %-16s %s\n' "$f" "${v:-<空>}"
done

say "内核"
printf '  %s\n' "$(uname -srm)"

say "Clevo WMI GUID（决定 clevo_wmi 能不能绑上）"
# clevo_interfaces.h:27-29 的三个 GUID
if [ -d /sys/bus/wmi/devices ]; then
  for g in ABBC0F6B-8EA1-11D1-00A0-C90629100000 ABBC0F6C-8EA1-11D1-00A0-C90629100000 ABBC0F6D-8EA1-11D1-00A0-C90629100000; do
    if ls /sys/bus/wmi/devices/ 2>/dev/null | grep -qi "$g"; then ok "存在 $g"; else no "缺 $g"; fi
  done
else
  warn "没有 /sys/bus/wmi/devices（内核可能没开 CONFIG_ACPI_WMI）"
fi

say "相关模块"
for m in clevo_wmi clevo_acpi tuxedo_io tuxedo_keyboard ite_8291 ite_829x; do
  if lsmod 2>/dev/null | awk '{print $1}' | grep -qx "$m"; then ok "$m 已加载"; else no "$m 未加载"; fi
done
if command -v modinfo >/dev/null 2>&1; then
  for m in clevo_wmi tuxedo_io; do
    modinfo "$m" >/dev/null 2>&1 && ok "$m 在本机内核树里可 modprobe" || no "$m 内核里没有（需要 extraModulePackages）"
  done
fi

say "用户态通道"
if [ -e /dev/tuxedo_io ]; then
  ok "/dev/tuxedo_io 存在: $(ls -l /dev/tuxedo_io | awk '{print $1, $3":"$4}')"
  printf '     clevoctl.py info 会在这里读到接口名和 hwcheck\n'
else
  no "/dev/tuxedo_io 不存在（tuxedo_io 模块没加载，或加载失败）"
fi

say "风扇 / 温度（hwmon）"
if compgen -G "/sys/class/hwmon/hwmon*" >/dev/null; then
  for d in /sys/class/hwmon/hwmon*; do
    name=$(cat "$d/name" 2>/dev/null)
    printf '  %s  name=%s\n' "$d" "$name"
    for f in "$d"/temp*_input; do
      [ -e "$f" ] || continue
      printf '      %s = %s m°C\n' "$(basename "$f")" "$(cat "$f" 2>/dev/null)"
    done
    for f in "$d"/fan*_input; do
      [ -e "$f" ] || continue
      printf '      %s = %s rpm\n' "$(basename "$f")" "$(cat "$f" 2>/dev/null)"
    done
    for f in "$d"/pwm*; do
      [ -e "$f" ] || continue
      printf '      %s = %s\n' "$(basename "$f")" "$(cat "$f" 2>/dev/null)"
    done
  done
else
  warn "没有 hwmon 节点 —— Clevo 通常靠 EC，风扇转速要经 clevo_wmi 的 FANINFO 读"
fi

say "键盘背光（LED class）"
if compgen -G "/sys/class/leds/*kbd*" >/dev/null; then
  for d in /sys/class/leds/*kbd*; do
    printf '  %s\n' "$(basename "$d")"
    for f in brightness max_brightness multi_intensity; do
      [ -e "$d/$f" ] && printf '      %s = %s\n' "$f" "$(cat "$d/$f" 2>/dev/null)"
    done
  done
else
  no "没有 *kbd* LED 节点。可能：clevo_wmi 未加载 / 键盘类型没识别 / 是 iTE 8291 per-key 方案"
fi
printf '  iTE RGB 设备: '
ls /sys/bus/i2c/devices 2>/dev/null | grep -qi 'i2c-.*' && echo "(i2c 总线存在，需接 ite_8291/829x)" || echo "未探测"
command -v openrgb >/dev/null 2>&1 && printf '  openrgb 已装\n'

say "EC 直读通道（备用方案，nbfc 那条路要用）"
[ -d /sys/kernel/debug/ec ] && ok "ec_sys debugfs 存在" || no "无 ec_sys（需 modprobe ec_sys write_support=1，写前务必先只读）"
command -v acpi_call >/dev/null 2>&1 && ok "acpi_call 可用" || no "无 acpi_call"
command -v ec_probe >/dev/null 2>&1 && ok "nbfc 的 ec_probe 可用" || no "无 ec_probe（nbfc-linux 提供）"

say "下一步"
cat <<'EOF'
  1) 若上面三个 Clevo GUID 都在、且 clevo_wmi 能 modprobe：
         sudo modprobe clevo_wmi tuxedo_io
         sudo ./clevoctl.py info
         sudo ./clevoctl.py fan info        # 记下 raw 值，和 hwmon 温度对表
  2) 试性能档：sudo ./clevoctl.py profile --probe    # 每档 3 秒，人肉记哪档风扇/功耗变
  3) 试风扇：  sudo ./clevoctl.py --dry-run fan set 40 && sudo ./clevoctl.py fan set 40
         sudo ./clevoctl.py fan auto        # 一定记得切回自动，别把本子烤了
  4) Fn 键（Fn+1 最大风扇 / Fn+3 性能档 / Fn+Esc Control Center）：
         sudo acpi_listen                   # 按一遍 Fn 键，看有没有事件、code 是多少
     有事件 → 用 keyd 或 ACPI 规则映射到 clevoctl；没事件 → 这几个键是 EC 内部消费的，Linux 侧拿不到
EOF
