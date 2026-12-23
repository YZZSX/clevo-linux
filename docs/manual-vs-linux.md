# 顺着手册：Clevo PC50（PC5070 HR/HRHS/HP-D）在 Linux 上能接回多少

手册来源：你给的 `Manual_G_1110.zip` → `Manual.pdf`（340 页，FrameMaker 9，2021-08-24）
+ `Manual5.pdf`（164 页多语简明版）。两本内容一致，以 `Manual.pdf` 为准。

**一句话结论**：附录 B 的四块功能，三块在 Linux 上有真通道，而且不用买 TUXEDO 机器也能用——
因为 TUXEDO 自家的 Clevo 驱动**没有 DMI 厂商白名单**。第四块（Flexikey）没有等价物。

> **第二轮已在你那台 PC50HR 上取证**：dump 了 ACPI 表、反编译了 DSDT（`firmware/DSDT.dsl`）、
> 拆了已装的 Control Center 九个 appxbundle。GUID、命令号、值域现在都是固件级证据，
> 并且因此发现并修掉了我自己的一处 bug。细节与行号见 **`verify-dsdt.md`**。

---

## 一、手册说了什么（原文核对，不是回忆）

| 手册位置 | 功能 | 原文关键点 |
|---|---|---|
| 表 1-4（1-13 页） | Fn 热键 | `Fn+1` = 风扇全速（"recommended to use Maximum fan speed when playing games"）；`Fn+3` = 循环 Power Modes；`Fn+Esc` = 打开 Control Center；`Fn+Backspace` = Flexikey 开/关；`Fn+` 键盘灯 |
| 1-14 页 / B-2 | Control Center | 一个壳，链到 Power Modes、Fan、LED Keyboard、Flexikey 四块 |
| B-3 | **Fan Speed Setting** | 三档：Maximum / Automatic / **Custom**。Custom 是拖 CPU 或 GPU 风扇曲线上的**两个中点节点**，然后点 Save。原文：*"these settings can be overridden by the system as a safety precaution"* |
| B-4 | **Power Modes** | 四档：Power Saving / Quiet / Entertainment / Performance。省电档"CPU Turbo 开、dGPU Turbo 关"，Quiet "降 CPU 与 dGPU 功耗" |
| B-5 ~ B-9 | **LED Keyboard** | 两种硬件：白光多色背光 / "Per Key" 全彩（出厂选配）。亮度 1-4 级、Sleep Timer、颜色板、7 种效果（Wave / Breath / Scan / Blink / Random / Ripple / Snake）、Override Boot Effect |
| B-10 ~ B-12 | **Flexikey®** | Express Key（一键多键）、Express Text（一键字符串）、Disable（废键）、Statistics；最多 12 个 Profile，可导入 PNG 图标；键盘宏 + 鼠标宏 |
| 附录 D | 硬件 | HM570 芯片组、DDR4-3200 双通道、15.6"/17.3" 两种 Model A/B、键盘 `Full Size & Multi-Color Illuminated LED` 或 `Full Color "Per Key"`（Factory Option） |

---

## 二、Linux 侧的真实通道（源码取证）

全部来自 `tuxedocomputers/tuxedo-drivers` @ `be20bb8a`（2026-12-17，版本 4.26.1）：

| 事实 | 证据 |
|---|---|
| `clevo_wmi` **不查 DMI 厂商**，只查两个 WMI GUID 存在，并且 `0x52`（读 BIOS 特性）能返回合理值 | `src/clevo_wmi.c:89-110` |
| `tuxedo_io`（提供 `/dev/tuxedo_io`）**不调用** `tuxedo_is_compatible()` | `grep -rn tuxedo_is_compatible src/` 只命中 `tuxedo_keyboard.c`、`nb04/*`、`nb05/*` |
| 所以：非 TUXEDO 的 Clevo，只要 GUID 在，`clevo_wmi + tuxedo_io` 就能起 | 上面两条 |
| WMI 命令号：`0x68` 设风扇值、`0x69` 回自动、`0x79`(sub `0x19`) 设性能档、`0x67` 设 RGB、`0x63/0x64/0x6e` 读风扇、`0x27/0x3D` 白光亮度 | `src/clevo_interfaces.h:35-74` |
| 风扇值域是 **0..255 不是百分比**；写进去 `<31` 会被夹成 0（关），`<63` 夹成 63（=25%） | `src/tuxedo_io/tuxedo_io.c:48-49, 360-378` |
| 灯效不走 ioctl，走内核 LED class：`white:kbd_backlight` 和 3 个 `rgb:kbd_backlight`（3 zone） | `src/clevo_leds.h:204, 303-320` |
| ioctl 编号（已用 gcc 编译真实头文件核对，10/10 一致） | `R_CL_FANINFO1 0x8008ed10`、`W_CL_FANSPEED 0x4008ee10`、`W_CL_FANAUTO 0x4008ee11`、`W_CL_PERF_PROFILE 0x4008ee15` |
| `nixpkgs` 你 pin 的 rev `23bf3288` 里 **没有** tuxedo-drivers / tuxedo-keyboard / tuxedo-control-center | 逐个 `raw.githubusercontent` 探，全 404 → 得自己打（本目录给了 derivation） |
| `nbfc-linux` 327 个机型配置里 **Clevo = 0 个** | 克隆后 `ls share/nbfc/configs \| grep -ic clevo` → `0`。走 EC 这条路要自己从 DSDT 撸 |

---

## 三、对照表：手册每一项 → Linux 怎么落地

| 手册功能 | Linux 通道 | 命令 | 可行性 |
|---|---|---|---|
| **Fan：Automatic** | `W_CL_FANAUTO`（WMI `0x69`，**按位**：bit0..3 = 风扇1..4） | `clevoctl fan auto` / `fan auto 1 2` | ✅ 固件确认（DSDT:62038） |
| **Fan：Maximum** | `W_CL_FANSPEED` 写 255 | `clevoctl fan set 100` | ✅ |
| **Fan：Custom 曲线** | 手册的"两个中点节点"= 三段折线。Linux 侧没有固件侧曲线接口，只能**用户态**按温度查表写死值 | `clevoctl fan set N` + `nix/clevo-control.nix` 里的 `fanCurve` | ⚠️ 能跑，但随时被 EC 安全策略顶掉（手册自己就这么写的） |
| **读风扇转速/温度**（曲线图的数据源） | `R_CL_FANINFO1/2/3`（`0x63/0x64`）：24 位、高字节先 | `clevoctl fan info` | ✅ 结构经 DSDT 确认（:61167），高 8 位温度 / 低 16 位 RPM 仍是推断 |
| **Power Modes 四档** | `W_CL_PERF_PROFILE`（WMI `0x79`+`0x19`）：固件**只接受 0..3**，查 `APPM={2,3,1,0}` 写 EC | `clevoctl profile 0..3` | ✅ 值域被固件关死（:62466）；名字对应仍需对 UI |
| **LED：白光亮度 / 3 区 RGB** | 内核 LED class，`/sys/class/leds/white:kbd_backlight`、`rgb:kbd_backlight` | `clevoctl led list / brightness N / rgb "R G B"` | ✅ 前提是 `clevo_wmi` 认出键盘类型；KDE 的键盘背光滑块直接可用（上游专门为 KDE 写了 multicolor 适配） |
| **LED：Per-Key 效果**（Wave/Ripple…） | 只有 iTE 8291/829x 方案的机器才有；效果引擎在 Windows 应用里，驱动只给逐键 RGB | 仓里 `src/ite_8291*`、`ite_829x` | ❌ 效果得自己写动画循环，意义不大 |
| **摄像头 / 飞行模式 / 触控板开关**（Fn 那几项） | `W_CL_WEBCAM_SW / FLIGHTMODE_SW / TOUCHPAD_SW` | `clevoctl switch touchpad off` | ✅ |
| **Fn+1 / Fn+3 / Fn+Esc 热键本身** | EC 可能自己消费掉，也可能发 ACPI 事件 | `acpi_listen` 探 | ❓ 必须上机看有没有事件码 |
| **Flexikey**（Express Key/Text、废键、宏） | 没有等价物。功能上最接近的是 **keyd**（键重映射/宏，systemd 服务，纯配置） | keyd | 🔁 换工具，别指望移植 |

---

## 四、这套东西怎么跑起来

```bash
# 0. 先探（只读，不写任何东西）
./probe-clevo.sh

# 1. 加载模块（NixOS 用 nix/clevo-control.nix，别手动 modprobe）
sudo modprobe clevo_wmi tuxedo_io
sudo ./clevoctl.py info

# 2. 读风扇原始值，和 hwmon 温度对表（这一步决定 FANINFO 怎么解包）
sudo ./clevoctl.py fan info

# 3. 性能档逐档试，人工记录哪档是 Quiet / Performance
sudo ./clevoctl.py profile --probe

# 4. 风扇（先 dry-run 看它要下发什么）
sudo ./clevoctl.py --dry-run fan set 40
sudo ./clevoctl.py fan set 40
sudo ./clevoctl.py fan auto      # 用完一定切回自动

# 5. 灯效
./clevoctl.py led list
echo 2 | sudo tee /sys/class/leds/white:kbd_backlight/brightness
echo "255 40 0" | sudo tee /sys/class/leds/rgb:kbd_backlight/multi_intensity
```

NixOS 接法（`nix/clevo-control.nix`）：

```nix
services.clevo-control = {
  enable = true;
  extraGroups = [ "yzzsx" ];        # 免 sudo 跑 clevoctl
  kernelModules = [ "clevo_wmi" "tuxedo_io" ];   # WMI 不通就换 clevo_acpi
  fanCurve.enable = false;          # 想顶掉自动策略再开
};
```

`nix/tuxedo-drivers.nix` 里的 `hash` 是 **NAR 哈希**（`sha256-fxJEYDkN…`），
已经用 `builtins.fetchTarball` 带着它真取过一次，不是 tarball 文件哈希——
上一轮在 `fetchTarball` 上踩过这个坑，这次提前验了。

---

## 五、明确没验证的

1. **没在任何 Clevo 真机上跑过**。写这文件的机器是容器（`systemd-detect-virt → container-other`，无 `/dev/dri`）。
2. **`tuxedo-drivers` 没编译过**——这里没有 kernel build。语法 `nix-instantiate --parse` 过，逻辑按上游 Makefile 写的（上游 `make install` 会 `cp -r usr /`，仓库里没 `usr/`，所以我改成了直接 `modules_install`）。
3. ~~FANINFO 的位打包~~ → 已从 DSDT 解出：24 位、高字节先（`verify-dsdt.md` §4）。
   只剩"高 8 位=温度、低 16 位=RPM"这一步是推断，上机拿 hwmon 对一次即可。
4. ~~perf profile 0..4 的语义~~ → 值域确认为 **0..3**（固件 `Local2 < 0x04`），`APPM` 表给出
   索引→EC 值映射。**仍缺**索引 0..3 与 Power Saving/Quiet/Entertainment/Performance 的对应。
5. **Fn 键事件码**：`acpi_listen` 才能知道。
6. **你这台是不是 Clevo**：手册是 HM570 的 PC50 系列（11 代）。如果目标是 mech 那台装了 14900HX 的机器，得先看 `sys_vendor`——不是 Clevo 这套就用不上。

---

## 六、跟 Noctalia 的接口（下一步才做）

`clevoctl` 是纯 CLI，任何 bar widget 都能调：

- 性能档按钮 → `clevoctl profile N`
- 风扇档 → `clevoctl fan set N` / `fan auto`
- 键盘背光 → 直接写 LED class，Noctalia 那边不用碰 Clevo 代码

**不要**做的事：别把 `fanCurve` 开机默认打开。手册那句"系统会为安全覆盖"是真的，
EC 会在过热时抢回控制权，用户态曲线看起来"时灵时不灵"，很容易被当成 bug 查半天。
