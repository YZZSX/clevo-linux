# 第二轮取证：从你这台机器的固件 + Control Center 里读出来的

上一轮我说"命令层对上、语义层没验"。这一轮读了 `D:\PC50HR` 和你机器上已装的
`C:\Program Files (x86)\ControlCenter`，把语义层补掉了一大半，而且推翻了我自己的一处实现。

---

## 0. 机器身份（Windows 侧读到，不是手册推的）

| 项 | 值 |
|---|---|
| Manufacturer / Model | HASEE Computer / `PC5x_7xHP_HR_HS` |
| BaseBoard | Notebook / `PC5x_7xHP_HR_HS` |
| BIOS | `1.07.11`，2022-03-08 |
| CPU | 11th Gen Intel i9-11900H |
| ACPI 设备 | `CLV0001`(Acpi Bridge)、`CLV0002`(Acpi Bridge1)、`PNP0C14\0`、`\OPT1`、`\0X00` |

`D:\PC50HR` 里：`B10711`(BIOS)、`EC10705.zip`(EC 固件)、`Drivers.zip`(3.1G)、`VBIOS.zip`、
`Drivers\07_CC30`(Control Center 3.0 安装包)、`Options\04_SpeedShift`。
已装版本是 105 个文件的 UWP 组合：`CC3.0` / `FanSpeedSetting` / `Keyboard` / `EnergySave` /
`BatteryUtility` / `CPU_OC` / `GPUOverclocking` / `FnKey` / `Flexikey` 九个 appxbundle。

---

## 1. GUID：之前的"待上机确认"关门了

用 `GetSystemFirmwareTable` 把 ACPI 表 dump 出来（`firmware/DSDT.aml`，345,625 字节），
`iasl -d` 反编译成 `firmware/DSDT.dsl`（71,250 行）。DSDT 第 60725 行起：

```asl
Device (WMI)
{
    Name (_HID, "PNP0C14")
    Name (_UID, Zero)          // ← 对应 ACPI\PNP0C14\0
    Name (_WDG, Buffer (0x3C)  // 60 字节 = 3 条
    {
        0x6D,0x0F,0xBC,0xAB, ... 0x42,0x42,0x01,0x02,   // ABBC0F6D method, obj 0x42
        0x6B,0x0F,0xBC,0xAB, ... 0xD0,0x00,0x01,0x08,   // ABBC0F6B event,  obj 0xD0
        0x6C,0x0F,0xBC,0xAB, ... 0xD1,0x00,0x01,0x08    // ABBC0F6C email,  obj 0xD1
    })
```

`clevo_wmi` 要的那两个 GUID（method `ABBC0F6D`、event `ABBC0F6B`）**都在固件里**，
`_UID=0` 正好是 `ACPI\PNP0C14\0` 这个实例。

而且探针也是真的实现的（DSDT:61143）：

```asl
If ((ToInteger (Arg1) == 0x52)) { Return (PSF1) }   // 非 0xffffffff → probe 会过
```

---

## 2. 命令表（带 DSDT 行号，全部从 AML 反编译出来）

| 命令 | DSDT 行 | 实际做了什么 |
|---|---|---|
| `0x52` | 61143 | 读能力位 `PSF1`（`clevo_wmi` 的探针） |
| `0x63` | 61167 | 风扇1：`FCMD=0xC0` 读 sub2 → 高字节；再读 sub3 → 中/低字节，拼 **24 位** |
| `0x64` | 61199 | 风扇2：`FCMD=0xC0` 读 sub0 → 3 字节 |
| `0x68` | 62018 | 设风扇：参数字节0→`FDAT=1`、字节1→`FDAT=2`……每风扇一字节，最后 `FCMD=0xC1` |
| `0x69` | 62038 | 回自动：**按位**，bit0→`FDAT=0xFF,FBUF=1`；bit1→`FBUF=2`；bit2→3；bit3→4；`FCMD=0xC1` |
| `0x79` | 62300 | 复合命令：`arg>>24` = 子命令，低 3 字节 = 值 |
| `0x79` sub`0x19` | 62466 | 性能档（见下） |
| `0x27` / `0x3D` | 61569 / 61067 | 写 / 读白光键盘背光 |
| `0x67` | — | 写 RGB（DSDT 里走另一支） |

---

## 3. 性能档：值域被固件关死了

```asl
If ((ToInteger (Arg1) == 0x79))
{
    Local1 = ((ARGS & 0xFF000000) >> 0x18)   // 子命令
    Local2 = (ARGS & 0x00FFFFFF)             // 值
    Switch (Local1)
    {
        Case (0x19)                          // 性能档
        {
            If ((PSF4 & 0x04))               // 能力位，没有就整个忽略
            {
                Local2 = (Local2 & 0x7F)
                If ((Local2 < 0x04))         // ★ 只接受 0..3
                {
                    EC.APRD = 1; EC.FDAT = 1
                    EC.FBUF = APPM [Local2]  // ★ 查表
                    EC.FCMD = 0xD8
                    EC.CPCM = Local2         // 当前档位存进 EC
                    If ((ARGS & 0x80)) { EC.DTTF = 1; Local2 |= 0x40 }  // 另一个变体位
                    PRM0 = 0x11; PRM1 = Local2; SSMP = 0xC0
                    ...
```

映射表在 DSDT:5160：

```asl
Name (APPM, Buffer (0x04) { 0x02, 0x03, 0x01, 0x00 })
```

即 **档位 i → 写进 EC 的值是 `APPM[i]`**：`0→0x02`、`1→0x03`、`2→0x01`、`3→0x00`。
不是单调的，所以不能靠"0 是最省电"猜。

上一轮我给的范围是 `0..4`、要 `--probe` 试。现在收窄成 **`0..3`，超了固件直接忽略**。

---

## 4. FANINFO 是怎么打包的（上游没注释，这里有）

```asl
EC.FDAT = 0x02; EC.FCMD = 0xC0; Stall(5)
Local1 = EC.FBF2                    // 最高字节
EC.FCMD = 0
EC.FDAT = 0x03; EC.FCMD = 0xC0; Stall(5)
Local2 = EC.FDAT                    // 最低字节
Local0 = EC.FBF2                    // 中间字节
Local0 = (Local0 << 8) | Local1
Local0 = (Local0 << 8) | Local2     // → 24 位，高字节先
```

结构确定：**24 位，byte2 来自第一次读、byte1/byte0 来自第二次读**。
按 Clevo/tccd 的惯例，高 8 位是温度（°C）、低 16 位是转速（RPM）——
**这一条仍然是推断**，但结构本身是固件里写死的，不是猜的。

---

## 5. 我上一轮给的工具有个真 bug（已修）

`clevoctl fan auto` 原来发的是 `0`。但 `0x69` 是 **按位释放**：

```asl
If ((Local4 & One))  { FDAT=0xFF; FBUF=1; FCMD=0xC1 }   // 只有 bit0 → 风扇1 回自动
If ((Local4 & 0x02)) { ... FBUF=2 ... }
```

传 `0` = 一个风扇都不动，**静默无效**。改成 `0xF`（四个全放回自动）。

---

## 6. Control Center 的 UI 语义（从 `FanSpeedSetting.exe` 符号里挖的）

| 符号 | 对应手册的什么 |
|---|---|
| `RB_FAN_auto_Checked` / `custom_Checked` / `Silent_Checked` / `turbo_Checked` / `Maxq_Checked` | 风扇档位其实是**五档**：Auto / Silent / Turbo / MaxQ / Custom（手册只写了 Maximum/Automatic/Custom 三种） |
| `UI_TurboFan_CPU1`、`UI_TurboFan_CPU2`、`GPU1`、`GPU2` | 手册说的"拖任意一个中点节点"= CPU 曲线 2 个节点、GPU 曲线 2 个节点 |
| `slider_FAN_AutoOffset_ValueChanged`、`comboBox_FanAutoOffset_SelectionChanged` | 手册的 Offset 滑块（还有下拉框） |
| `R_FanLayer2_AntiDustMode2` | 防尘模式（Linux 侧还没接口） |
| `get_FanOCMode` / `set_FanOCMode` | 显卡超频模式，与风扇耦合 |
| `ClevoMsg_ControlCenter_WMI`、`SendMsg_WMI CMD` | 走 WMI 发命令（即上面 0x68/0x69/0x79 那一套） |
| `DEVINTERFACE_ACPI_BRIDGE`、`IOCTL_ACPIBIOS_READ_METHOD`、`ACPIBIOS_EVENT` | 另一条通道：Insyde AcpiBridge（`CLV0001/0002`）+ `InsydeDCHU.dll`，用于 BIOS/事件 |

所以 CC 是**双通道**：风扇/性能档走 WMI，BIOS 读写和 Fn 事件走 AcpiBridge。

---

## 7. 还没解决的

1. **索引 0..3 ↔ 手册四档名字**：APPM 只给 EC 值，不给名字。要定下来得看 CC 的
   `mtlanguage.ini` / `EnergySave` 包里档位和索引的绑定。
2. `0x79` **sub`0x01`** 那组 `FCMD=0xD7`、`FDAT=0x02/0x10/0x08` 是干什么的（可能是充电阈值/背光）。
3. **Linux 侧还是零**。这次所有证据都在 Windows 侧读的固件和安装包上——
   GUID 和命令是固件里的东西，与 OS 无关，所以对 Linux 成立；
   但"`clevo_wmi` 真的绑上、`/dev/tuxedo_io` 真的能写"仍然要换 Linux 启动后跑一遍 probe。

---

## 8. Fn 组合键在 Linux 上：为什么大部分"按了没反应"

### 根因：厂商键全部汇到一个 `NEVT`

DSDT 里有 56 处 `NEVT(...)` 调用，实现只有 6 行（DSDT:65114）：

```asl
Method (NEVT, 2, NotSerialized)
{
    If (^^^^DCHU.HKDR)            // Insyde AcpiBridge (ACPI\CLV0002) 就绪
    {
        ^^^^DCHU.EVNT = Arg0      // 把事件码塞进设备属性
        Notify (DCHU, Arg1)       // 只通知 DCHU 这个设备
    }
    ElseIf (^^^^WMI.HKDR)         // PNP0C14\0 就绪
    {
        ^^^^WMI.EVNT = Arg0
        Notify (WMI, 0xD0)        // 只通知 WMI 设备
    }
}
```

**它不产生任何键盘扫描码**，只把事件码丢给 `ACPI\CLV0002` 或 `PNP0C14\0`。
Windows 侧由 `HKKbdFltr.sys` / `HKFltrLib` 接走再派给 Control Center。
Linux 没有这个消费者，`Notify` 到一个没人认领的设备 → **静默丢弃**，
连 `acpi_listen` 都不会打印。

### 按 EC 查询号分类（`_Qxx` → 事件码）

| EC 查询 | 事件码 | 性质 |
|---|---|---|
| `_Q0A` | `0x5D`（或 `OEM4`） | 厂商键 |
| `_Q0B` / `_Q13` / `_Q39` | `OEM4`（EC 寄存器现值） | 厂商键（原样转发） |
| `_Q0C` | `0xFB` | 厂商键 |
| `_Q0E` / `_Q0F` | `0xFA` | 厂商键 |
| `_Q10` | `0x94`（另 `Notify(GFX0,0x80)`） | 显示相关 |
| `_Q11` / `_Q12` | — | `Notify(LCD0, 0x87/0x86)` 显示切换 |
| `_Q14` | — | `HIDD.HPEM(0x08)` / `BTRK()` → 触控板 |
| `_Q15` | `0xC2` + `Notify(SLPB,0x80)` | 睡眠键 |
| `_Q19` / `_Q1E` / `_Q35` / `_Q4A` / `_Q56` | `Local0`（EC 值） | 厂商键 |
| `_Q1B` | `0xC0` | 厂商键 + 盖子 |
| `_Q40` | `0xFE` | 厂商键 |
| `_Q50` | `0x6B/0x74/0x75/0x7B` | 厂商键（看 EC `OEM4` 分支） |
| `_Q59` / `_Q5A` / `_Q5D` | `0x61` / `0x60` / `0x59` | 厂商键 |
| `_Q16` / `_Q17` / `_Q46` / `_Q62` | — | 电源/电池/雷电 状态变化 |

配套设备：`DCHU`（Insyde AcpiBridge，`ACPI\CLV0002`，属性 `HKDR`/`EVNT`）、
`WMI`（`PNP0C14\0`，`_WDG` 第二条 `ABBC0F6B`）、`HIDD`（`_HID=INTC1051`）。

### 三档判定

| 类 | 哪些键 | Linux |
|---|---|---|
| **EC 直出扫描码** | 音量 −/+（Fn+F5/F6）、亮度 −/+（Fn+F8/F9） | ✅ 开箱可用。DSDT 里**没有** `_BCM`/`_BQC`，亮度走 Intel 原生背光，说明 EC 直接吐 PS/2 码 |
| **标准 ACPI notify** | 睡眠（Fn+F12 → `SLPB`）、显示切换（Fn+F7 → `LCD0` 0x87/0x86）、触控板（`HIDD.HPEM`） | ⚠️ 事件真发出去了，但只有认 `SLPB` 的 logind 和认 `LCD0` 的驱动会动；niri/sway 得自己 bind |
| **NEVT 厂商通道** | 风扇 Fn+F1、电源模式 Fn+3、Control Center Fn+Esc、摄像头 Fn+F10、飞行 Fn+F11、背光灯 Fn+1..4、Flexikey Fn+Backspace | ❌ 键按下去 Linux 收不到任何东西 |

**关键**：手册附录 B 那四块功能（风扇 / 电源模式 / 灯效 / Flexikey）**全部落在第三类**。
所以 Linux 上不是"功能做不出来"，而是"按键这条路走不通"——只能由 `clevoctl`
从另一头（WMI 方法 `0x68`/`0x69`/`0x79`）直接写 EC。

### 上机 3 条命令验完

```bash
sudo evtest            # 按 Fn+F5/F6/F8/F9：能看到 KEY_VOLUMEUP / KEY_BRIGHTNESSUP 就是第一类
acpi_listen            # 按 Fn+F12 / Fn+F7：出现 00000080 ... 就是第二类
acpi_listen            # 按 Fn+3 / Fn+Esc / Fn+F1：一片空白 = 第三类（预期）
```

### 想让这些键真的能用

需要一个小驱动去 bind `ABBC0F6B`，把 `WMI.EVNT` 读出来再 `input_report_key`。
tuxedo-drivers 不干这事（它只做风扇/性能/背光），nbfc 也不干。
要的话我可以写一个 ~200 行的 `clevo-hotkeys`，把这 10 个事件码翻成 KEY_* 再绑到你的 bar 上。
