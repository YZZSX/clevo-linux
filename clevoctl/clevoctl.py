#!/usr/bin/env python3
"""clevoctl —— 直接走 /dev/tuxedo_io 的 ioctl，控制 Clevo EC 暴露的风扇 / 性能档 / 设备开关。

通道来源（一手）：tuxedocomputers/tuxedo-drivers @ be20bb8a
  src/tuxedo_io/tuxedo_io_ioctl.h  → ioctl 编号
  src/tuxedo_io/tuxedo_io.c        → 参数打包方式
  src/clevo_wmi.c + clevo_interfaces.h → 底层 WMI 命令
这些 ioctl 编号已用 gcc 编译真实头文件核对（见 README「取证」一节），不是猜的。

注意：本文件是"能力映射"，不是实测过的成品。EC 行为随模具/BIOS 版本变化，
所有写操作请先用 --dry-run 打印，再上机逐条确认。
"""

from __future__ import annotations

import argparse
import fcntl
import glob
import os
import struct
import sys

DEV = os.environ.get("CLEVOCTL_DEV", "/dev/tuxedo_io")

# ---------------------------------------------------------------- ioctl 编号
_IOC_MAGIC = 0xEC
_IOC_READ = 2   # 内核 -> 用户
_IOC_WRITE = 1  # 用户 -> 内核
_PTRSZ = struct.calcsize("P")  # 头文件里 size 字段是 sizeof(int32_t*) / sizeof(char*)


def _ioc(direction: int, typ: int, nr: int, size: int | None = None) -> int:
    size = _PTRSZ if size is None else size
    return (direction << 30) | (size << 16) | (typ << 8) | nr


CL_R = _IOC_MAGIC + 1  # 0xED
CL_W = _IOC_MAGIC + 2  # 0xEE

R_MOD_VERSION = _ioc(_IOC_READ, _IOC_MAGIC, 0x00)   # 0x8008ec00
R_HWCHECK_CL = _ioc(_IOC_READ, _IOC_MAGIC, 0x05)    # 0x8008ec05
R_CL_HW_IF_STR = _ioc(_IOC_READ, CL_R, 0x00)        # 0x8008ed00
R_CL_FANINFO1 = _ioc(_IOC_READ, CL_R, 0x10)         # 0x8008ed10
R_CL_FANINFO2 = _ioc(_IOC_READ, CL_R, 0x11)
R_CL_FANINFO3 = _ioc(_IOC_READ, CL_R, 0x12)
R_CL_WEBCAM_SW = _ioc(_IOC_READ, CL_R, 0x13)
R_CL_FLIGHTMODE_SW = _ioc(_IOC_READ, CL_R, 0x14)
R_CL_TOUCHPAD_SW = _ioc(_IOC_READ, CL_R, 0x15)
W_CL_FANSPEED = _ioc(_IOC_WRITE, CL_W, 0x10)        # 0x4008ee10
W_CL_FANAUTO = _ioc(_IOC_WRITE, CL_W, 0x11)         # 0x4008ee11
W_CL_WEBCAM_SW = _ioc(_IOC_WRITE, CL_W, 0x12)
W_CL_FLIGHTMODE_SW = _ioc(_IOC_WRITE, CL_W, 0x13)
W_CL_TOUCHPAD_SW = _ioc(_IOC_WRITE, CL_W, 0x14)
W_CL_PERF_PROFILE = _ioc(_IOC_WRITE, CL_W, 0x15)    # 0x4008ee15

# tuxedo_io.c:48-49 —— 写进去的是 0..255 原始值，不是百分比
FAN_RAW_MAX = 0xFF
FAN_ON_MIN_PERCENT = 25  # 低于它会被驱动夹到 0（关）或 25%

# 手册附录 B 的四档 Power Modes（顺序取自手册图 B-3）
PERF_MODES = ["PowerSaving", "Quiet", "Entertainment", "Performance"]


# ---------------------------------------------------------------- 底层读写
def _open():
    if not os.path.exists(DEV):
        sys.exit(
            f"找不到 {DEV}。先确认 clevo_wmi + tuxedo_io 两个模块已加载：\n"
            f"  lsmod | grep -E 'clevo|tuxedo_io'\n"
            f"  sudo modprobe clevo_wmi tuxedo_io\n"
            f"探测请跑 ./probe-clevo.sh"
        )
    return os.open(DEV, os.O_RDWR)


def _read_int(fd: int, cmd: int) -> int:
    buf = bytearray(4)
    fcntl.ioctl(fd, cmd, buf, True)
    return struct.unpack("<i", bytes(buf))[0]


def _write_int(fd: int, cmd: int, value: int) -> None:
    fcntl.ioctl(fd, cmd, struct.pack("<i", value))


def _read_str(fd: int, cmd: int, size: int = 64) -> str:
    buf = bytearray(size)
    fcntl.ioctl(fd, cmd, buf, True)
    raw = bytes(buf).split(b"\0")[0]
    return raw.decode("utf-8", "replace")


def _pct_to_raw(pct: int) -> int:
    return max(0, min(FAN_RAW_MAX, round(pct * FAN_RAW_MAX / 100)))


def _warn_percent(pct: int) -> None:
    lo = FAN_ON_MIN_PERCENT / 2  # 12.5% 以下 = 关
    if pct == 0:
        return
    if pct < lo:
        print(f"  ! {pct}% 低于 {lo:.1f}%，EC 会按“关风扇”处理", file=sys.stderr)
    elif pct < FAN_ON_MIN_PERCENT:
        print(f"  ! {pct}% 在关闭阈值与 {FAN_ON_MIN_PERCENT}% 之间，EC 会夹到 {FAN_ON_MIN_PERCENT}%", file=sys.stderr)


# ---------------------------------------------------------------- 子命令
def cmd_info(args) -> None:
    fd = _open()
    try:
        print(f"module_version : {_read_str(fd, R_MOD_VERSION, 32)}")
        print(f"hwcheck_clevo  : {_read_int(fd, R_HWCHECK_CL)}  (1 = Clevo 接口可用)")
        try:
            print(f"interface      : {_read_str(fd, R_CL_HW_IF_STR, 32)}")
        except OSError as e:
            print(f"interface      : (读不到: {e})")
    finally:
        os.close(fd)


def _decode_faninfo(raw: int) -> str:
    """FANINFO 打包方式：DSDT 里 0x63 分支写明是 24 位、高字节先（见 verify-dsdt.md §4）。
    高 8 位按 Clevo 惯例是温度 °C，低 16 位是转速 RPM —— 高置信推断，上机对一下 hwmon。"""
    v = raw & 0xFFFFFF
    temp = (v >> 16) & 0xFF
    rpm = v & 0xFFFF
    return f"raw=0x{v:06x}  temp≈{temp}°C  rpm≈{rpm}  (原始 0x{raw & 0xFFFFFFFF:08x})"


def cmd_fan(args) -> None:
    fd = None if (args.dry_run and args.action != "info") else _open()
    try:
        if args.action == "info":
            for i, cmd in enumerate((R_CL_FANINFO1, R_CL_FANINFO2, R_CL_FANINFO3), 1):
                try:
                    print(f"fan{i}: {_decode_faninfo(_read_int(fd, cmd))}")
                except OSError as e:
                    print(f"fan{i}: 不可用 ({e})")
            print("\n对照 hwmon 温度/转速：")
            for f in sorted(glob.glob("/sys/class/hwmon/hwmon*/temp*_input"))[:6]:
                try:
                    v = int(open(f).read()) / 1000
                    print(f"  {f} = {v:.1f} °C")
                except OSError:
                    pass
        elif args.action == "auto":
            # DSDT 里 0x69 是「按位释放」：bit0→风扇1、bit1→风扇2……
            # 传 0 等于什么都不做（这是上一版的 bug，见 verify-dsdt.md §5）。
            if args.percent:
                mask = 0
                for n in args.percent:
                    if not 1 <= n <= 4:
                        sys.exit("风扇编号 1..4")
                    mask |= 1 << (n - 1)
            else:
                mask = 0x0F  # 四个全放回自动
            if args.dry_run:
                print(f"[dry-run] ioctl({W_CL_FANAUTO:#x}, 0x{mask:x})")
            else:
                _write_int(fd, W_CL_FANAUTO, mask)
                print(f"已放回 EC 自动策略（mask=0x{mask:x}，手册里的 Automatic）")
        elif args.action == "set":
            pcts = args.percent
            if len(pcts) > 4:
                sys.exit("最多 4 个风扇值")
            raws = []
            for p in pcts:
                _warn_percent(p)
                raws.append(_pct_to_raw(p))
            while len(raws) < 4:
                raws.append(raws[0])  # 单值广播给所有风扇
            value = raws[0] | raws[1] << 8 | raws[2] << 16 | raws[3] << 24
            if args.dry_run:
                print(f"[dry-run] pct={pcts} -> raw={raws} -> ioctl({W_CL_FANSPEED:#x}, 0x{value:08x})")
            else:
                _write_int(fd, W_CL_FANSPEED, value - (1 << 32) if value & 0x80000000 else value)
                print(f"已设风扇 {pcts}% -> raw {raws}（手册里的 Custom/Manual）")
                print("  EC 会为安全策略覆盖手动值，属正常行为")
    finally:
        if fd is not None:
            os.close(fd)


def cmd_profile(args) -> None:
    if args.probe:
        fd = _open()
        try:
            print("逐档试打，每档 3 秒（固件只接受 0..3，见 DSDT `Local2 < 0x04`）：")
            for n in range(4):
                print(f"  profile {n} ...")
                _write_int(fd, W_CL_PERF_PROFILE, n)
                os.system("sleep 3")
            print("试完记得切回你想要的那档。名字顺序需与 CC 的 UI 对照（APPM={2,3,1,0}）。")
        finally:
            os.close(fd)
        return

    n = args.value
    if n is None:
        sys.exit("给个档位 0..3，或者用 --probe")
    if not 0 <= n <= 3:
        sys.exit("固件只接受 0..3（DSDT: `If ((Local2 < 0x04))`），超出直接忽略")
    if args.dry_run:
        print(f"[dry-run] ioctl({W_CL_PERF_PROFILE:#x}, {n})")
        return
    fd = _open()
    try:
        _write_int(fd, W_CL_PERF_PROFILE, n)
    finally:
        os.close(fd)
    name = PERF_MODES[n] if n < len(PERF_MODES) else "?"
    print(f"已请求性能档 {n}（按手册顺序猜作 {name}，名字对应仍需对 CC 的 UI）")


_SWITCHES = {
    "webcam": (R_CL_WEBCAM_SW, W_CL_WEBCAM_SW),
    "flightmode": (R_CL_FLIGHTMODE_SW, W_CL_FLIGHTMODE_SW),
    "touchpad": (R_CL_TOUCHPAD_SW, W_CL_TOUCHPAD_SW),
}


def cmd_switch(args) -> None:
    r_cmd, w_cmd = _SWITCHES[args.name]
    fd = _open()
    try:
        if args.state == "status":
            print(f"{args.name} = {_read_int(fd, r_cmd)}")
            return
        want = 1 if args.state == "on" else 0
        if args.dry_run:
            print(f"[dry-run] ioctl({w_cmd:#x}, {want})")
        else:
            _write_int(fd, w_cmd, want)
            print(f"{args.name} -> {args.state}")
    finally:
        os.close(fd)


def cmd_led(args) -> None:
    """灯效走内核 LED class（clevo_leds.h），不需要 ioctl。"""
    leds = sorted(glob.glob("/sys/class/leds/*kbd*"))
    if not leds:
        print("没有 /sys/class/leds/*kbd*。说明 clevo_wmi 没认出键盘类型，或本机是 iTE 8291/829x 方案（per-key）。")
        return
    if args.action == "list":
        for d in leds:
            name = os.path.basename(d)
            fields = []
            for f in ("brightness", "max_brightness", "multi_intensity"):
                p = os.path.join(d, f)
                if os.path.exists(p):
                    try:
                        fields.append(f"{f}={open(p).read().strip()}")
                    except OSError:
                        fields.append(f"{f}=?")
            print(f"{name}: {' '.join(fields)}")
        return
    target = next((d for d in leds if os.path.basename(d).startswith("white:")), leds[0])
    if args.action == "brightness":
        p = os.path.join(target, "brightness")
        v = args.value
        if args.dry_run:
            print(f"[dry-run] echo {v} > {p}")
        else:
            open(p, "w").write(str(v))
            print(f"{p} <- {v}")
    elif args.action == "rgb":
        p = os.path.join(target, "multi_intensity")
        if not os.path.exists(p):
            print(f"{target} 不支持 RGB（multi_intensity 不存在）→ 只有白光背光或 per-key 方案")
            return
        val = args.value
        if args.dry_run:
            print(f"[dry-run] echo '{val}' > {p}")
        else:
            open(p, "w").write(val)
            print(f"{p} <- {val}   (格式 'R G B'，各 0-255)")


def cmd_ioctl_numbers(_args) -> None:
    """自检：打印硬编码的编号，方便和 gcc 编出来的头文件值对表。"""
    for name in ("R_MOD_VERSION", "R_HWCHECK_CL", "R_CL_HW_IF_STR", "R_CL_FANINFO1",
                 "W_CL_FANSPEED", "W_CL_FANAUTO", "W_CL_PERF_PROFILE",
                 "W_CL_WEBCAM_SW", "W_CL_FLIGHTMODE_SW", "W_CL_TOUCHPAD_SW"):
        print(f"{name:18s} {globals()[name]:#010x}")


def main() -> None:
    ap = argparse.ArgumentParser(description="Clevo EC 控制（走 tuxedo_io ioctl）")
    ap.add_argument("--dry-run", action="store_true", help="只打印，不下发")
    sub = ap.add_subparsers(dest="cmd", required=True)

    sub.add_parser("info", help="版本 / Clevo 接口是否可用").set_defaults(func=cmd_info)

    p_fan = sub.add_parser("fan", help="风扇")
    p_fan.add_argument("action", choices=["info", "auto", "set"])
    p_fan.add_argument("percent", nargs="*", type=int, help="fan set 用：百分比，1 个广播或最多 4 个")
    p_fan.set_defaults(func=cmd_fan)

    p_prof = sub.add_parser("profile", help="性能档（手册 Power Modes）")
    p_prof.add_argument("value", nargs="?", type=int)
    p_prof.add_argument("--probe", action="store_true", help="0..4 逐档试打")
    p_prof.set_defaults(func=cmd_profile)

    p_sw = sub.add_parser("switch", help="摄像头 / 飞行模式 / 触控板（手册 Fn 键那几项）")
    p_sw.add_argument("name", choices=sorted(_SWITCHES))
    p_sw.add_argument("state", choices=["on", "off", "status"])
    p_sw.set_defaults(func=cmd_switch)

    p_led = sub.add_parser("led", help="键盘背光（sysfs，不走 ioctl）")
    p_led.add_argument("action", choices=["list", "brightness", "rgb"])
    p_led.add_argument("value", nargs="?", help="brightness 填数字；rgb 填 'R G B'")
    p_led.set_defaults(func=cmd_led)

    sub.add_parser("ioctl-numbers", help="自检编号").set_defaults(func=cmd_ioctl_numbers)

    args = ap.parse_args()
    if getattr(args, "func", None) is cmd_fan and args.action in ("set", "auto") and not args.percent and args.action == "set":
        sys.exit("fan set 需要百分比，例如 clevoctl fan set 40")
    args.func(args)


if __name__ == "__main__":
    main()
