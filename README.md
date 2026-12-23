# clevo-linux

Blue-thunder / Clevo 模具笔记本（HASEE 神舟、蓝天、TUXEDO 同宗）在 Linux 下的
**EC 控制与 Fn 热键**：

- `clevoctl` — 风扇 / 性能档 / 键盘背光 / 摄像头·飞行模式·触控板开关，用户态 CLI
- `clevo_hotkeys` — 内核模块，把 Fn 组合键接到 Linux input 层（这些键在 Linux 上本来是死的）
- `docs/` — 全部结论的**取证过程**：手册原文、反编译的 DSDT 片段、上游驱动源码对照

不是猜的：命令号、值域、事件通道都是从本机 DSDT（BIOS 1.07.11，Clevo PC5x_7xHP_HR_HS）
反编译 + Control Center 安装包符号里逐条读出来的，行号都写在文档里。

## 为什么需要这套东西

这类机器的厂商热键**不产生键盘扫描码**。EC 触发 ACPI 查询 `_Qxx`，`_Qxx` 调 `NEVT()`：

```asl
Method (NEVT, 2, NotSerialized)
{
    If (^^^^DCHU.HKDR) { ^^^^DCHU.EVNT = Arg0; Notify (DCHU, Arg1) }
    ElseIf (^^^^WMI.HKDR) { ^^^^WMI.EVNT = Arg0; Notify (WMI, 0xD0) }
}
```

两个 `HKDR` 都是「驱动就绪」握手位，`_INI` 里清 0，**必须由驱动发 `GCMD(0x46)` 置 1**，
否则 NEVT 什么都不做 —— 这就是「Linux 下按 Fn+3 / Fn+Esc 毫无反应」的根因，不是驱动没装对。

`clevo_hotkeys` 就是干这个的：置 `HKDR`、挂通知、读 `GCMD(0x01)` 拿事件码、转成 `KEY_*`。

## 支持范围

| 机型 | 状态 |
|---|---|
| Clevo PC5x_7xHP_HR_HS（HASEE PC50HR，BIOS 1.07.11 / EC 1.07.05） | 开发机型，DSDT 级取证完成，**未在真机 Linux 上跑过** |
| 其它 Clevo + Insyde H2O 且 `_WDG` 里有 `ABBC0F6B/F6D` 的机型 | 大概率可用，先跑 `scripts/probe-clevo.sh` |

## 安装

### 通用（DKMS，Arch / Debian / Fedora / openSUSE）

```sh
sudo cp -r hotkeys /usr/src/clevo-hotkeys-0.1.0
sudo dkms add -m clevo-hotkeys -v 0.1.0
sudo dkms build -m clevo-hotkeys -v 0.1.0
sudo dkms install -m clevo-hotkeys -v 0.1.0
sudo depmod -a
```

手动编译也行：`cd hotkeys && make && sudo make install`（`KDIR` 默认取当前内核）。

### NixOS

```nix
{
  imports = [ ./clevo-linux/nix/clevo-control.nix ];

  services.clevo-control = {
    enable = true;
    extraGroups = [ "你的用户名" ];
    hotkeys = {
      enable = true;
      keymap = "0x5d:KEY_F21,0x59:KEY_PROG1";  # 先留空标定，见下
    };
  };
}
```

### 风扇控制用不用 tuxedo-drivers

`clevoctl` 走 `/dev/tuxedo_io`，需要 `clevo_wmi`（tuxedo-drivers）提供 Clevo 接口。
`nix/tuxedo-drivers.nix` 是把这个 out-of-tree 模块打进 NixOS 的 derivation。
纯 Arch/Debian 直接 `dkms` 装 tuxedo-drivers 的上游包即可。

**`clevo_hotkeys` 与 `clevo_wmi` 不冲突**（这是设计上的关键点）：
`clevo_hotkeys` 占的是 `DCHU`（`_HID CLV0001`）那条命名空间路径 + 通知处理器；
`clevo_wmi` 占的是 WMI 事件 GUID。同时加载没问题 —— 事件被 `NEVT` 优先投给 DCHU，
`clevo_wmi` 的 notify 收不到东西，但它提供的 `clevo_interface` 照常给 `tuxedo_io` 用。

**不要加载 `clevo_acpi`**（tuxedo-drivers 里另一个模块）：它也绑 `CLV0001` 并装通知处理器，
会和我们抢；用 `modprobe.blacklist=clevo_acpi` 或 `blacklist clevo_acpi` 屏蔽掉。

## 标定热键（必须做一次）

事件码 → 按键的对应关系 Clevo 没有任何公开文档，只能现场按一遍：

```sh
sudo modprobe clevo_hotkeys verbose=1
sudo dmesg -w | grep 事件          # 或者 scripts/learn-hotkeys.sh
```

按 Fn+F1 / Fn+3 / Fn+Esc / Fn+F10 / Fn+F11 / Fn+2 / Fn+Backspace，每按一个记一行码，
然后写进 `keymap=`。上游 `tuxedo-drivers` 的 `clevo_keymap` 里验证过的几个可以作为起点
（注意：那是 TUXEDO 机型上的验证，本机需复核）：

| 事件码 | 上游含义 | 建议键 |
|---|---|---|
| `0x5D` | 触控板开关 | `KEY_F21` |
| `0xFC` / `0xFD` | 触控板关 / 开 | `KEY_F21` |
| `0x81` / `0x82` | 键盘背光 减 / 加 | `KEY_KBDILLUMDOWN` / `UP` |
| `0x83` | 背光循环模式 | `KEY_LIGHTS_TOGGLE` |
| `0x9F` | 背光总开关 | `KEY_KBDILLUMTOGGLE` |
| `0x85` / `0x86` | 无线开关 | `KEY_RFKILL` |
| `0x59` | 「Gauge」键（上游绑到 Control Center 组合键） | `KEY_PROG1` |

本机 DSDT 里出现的事件码集合（`_Qxx` → `NEVT`）：
`0x5D 0x59 0x60 0x61 0x6B 0x74 0x75 0x7B 0x94 0xFA 0xFB 0xFE 0xC0 0xC2 0xDE 0xDF`。

## 已知边界

- **风扇曲线**只能用户态按温度查表写死值，固件没有曲线接口；EC 会在它认为过热时覆盖，
  手册原文自己也写了 "these settings can be overridden by the system as a safety precaution"。
- **性能档**固件只接受 `0..3`（DSDT `If (Local2 < 0x04)`），映射表 `APPM = {0x02,0x03,0x01,0x00}`。
  索引和「省电/安静/娱乐/性能」四个名字的对应还没有证据能钉死。
- **Flexikey**（宏键）在 Linux 上没有等价物，要宏就用 `keyd` 自己写。
- **Per-Key 灯效**（7 种效果）逻辑在 Windows UWP 应用里，Linux 侧只有亮度。
- 亮度 / 音量那几个 Fn 键**本来就能用**（EC 直出 PS/2 码），不需要本项目。

## 双托管：GitHub + Gitee

两个远端都是公开的，同一份提交两边都推（默认双推，允许偶发落后，不做后台镜像）：

| 远端名 | 地址 |
|---|---|
| `origin` | https://github.com/YZZSX/clevo-linux （GitHub） |
| `gitee` | https://gitee.com/aviods/clevo-linux （Gitee，国内快） |

```sh
./scripts/mirror.sh            # 一条命令两个远端都推
git push origin main && git push gitee main   # 等价的手写版
```

克隆用哪个都行；国内网络建议 Gitee，`flake` 输入默认也指向 Gitee：

```nix
# 任何 flake 里这样接（仓库自带 flake，导出 nixosModules.default）
clevo-linux = {
  url = "git+https://gitee.com/aviods/clevo-linux";
  inputs.nixpkgs.follows = "nixpkgs";
};
# 然后 imports = [ inputs.clevo-linux.nixosModules.default ];
# 选项：services.clevo-control.{enable, extraGroups, hotkeys.{enable,keymap}, fanCurve.*}
```

单机不接 NixOS 模块也能用包：

```sh
nix build .#clevoctl        # 用户态控制
nix build .#clevo-hotkeys   # 内核模块（跟着调用方内核走）
nix build .#tuxedo-drivers  # clevo_wmi / clevo_acpi / tuxedo_io 等
```

## License

GPL-2.0-only
