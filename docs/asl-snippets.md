# 关键 ASL 片段（本机 DSDT，BIOS 1.07.11）

下面每一段都是从 `DSDT.aml` 用 `iasl -d` 反编译出来的原文，行号对应
`iasl` 输出。自己复现：

```sh
# Linux
sudo apt install acpica-tools
sudo cp /sys/firmware/acpi/tables/DSDT . && iasl -d DSDT
# Windows（PowerShell）
#   GetSystemFirmwareTable('ACPI', <EnumSystemFirmwareTables 拿到的 id>, ...) 导出 DSDT
```

## 1. `_WDG`：三个 Clevo GUID

```
Device (WMI)
    Name (_HID, "PNP0C14")
    Name (_UID, Zero)
    Name (_WDG, Buffer (0x3C) {
        0x6D,0x0F,0xBC,0xAB, ... 0x42,0x42,0x01,0x02,   // ABBC0F6D method
        0x6B,0x0F,0xBC,0xAB, ... 0xD0,0x00,0x01,0x08,   // ABBC0F6B event
        0x6C,0x0F,0xBC,0xAB, ... 0xD1,0x00,0x01,0x08    // ABBC0F6C email
    })
```

## 2. `NEVT`：厂商热键的唯一出口（DSDT:65114，全文 56 处调用）

```asl
Method (NEVT, 2, NotSerialized)
{
    If (^^^^DCHU.HKDR)
    {
        ^^^^DCHU.EVNT = Arg0
        Notify (DCHU, Arg1)
    }
    ElseIf (^^^^WMI.HKDR)
    {
        ^^^^WMI.EVNT = Arg0
        Notify (WMI, 0xD0)
    }
}
```

`HKDR` 在 `_INI` 里被清 0（DSDT:60746、66523），必须由驱动调 `GCMD(0x46)` 置 1
（DSDT:61621 / 69996）。

## 3. `DCHU`：AcpiBridge 设备，Linux 下 `_STA` 为 0（DSDT:66513）

```asl
Device (DCHU)
{
    Name (_HID, "CLV0001")
    Name (_UID, One)
    Name (EVNT, Zero)
    Name (HKDR, Zero)
    Method (_STA, 0, NotSerialized)
    {
        If ((((PSF0 & 0x80) == Zero) || (OSYS < 0x07DC))) { Return (Zero) }
        Return (0x0F)
    }
    Method (GCMD, 3, Serialized)
    {
        Name (ARGP, Buffer (0x100) { 0x00 })
        Name (ARGS, Zero)
        ARGP = DerefOf (Arg2 [Zero])          // ← Arg2 必须是 Package{Buffer}
        CreateField (ARGP, Zero, 0x20, BINT)
        ARGS = BINT
        Local0 = Zero
        If ((ToInteger (Arg1) == One))        // 读事件码
        {
            If (HKDR) { Local0 = EVNT }
            Return (Local0)
        }
        ...
        If ((ToInteger (Arg1) == 0x46))       // 握手：驱动就绪
        {
            HKDR = One
            PRM0 = 0x12
            SSMP = 0xC0
            ...
        }
```

`OSYS` 的取值逻辑在 `\_SB._INI`（DSDT:23826）：全部 `_OSI("Windows ...")` 都为假，
`_OSI("Linux")` 也匹配不上时落到 `OSYS = 0x03E8` → `_STA` 返回 0 → 设备不枚举。
**这正是本项目能安全占用它的原因**：设备不存在，没人抢；命名空间对象和方法却都在。

## 4. 风扇：`0x68` 写、`0x69` 按位回自动（DSDT:62018 / 62038）

```asl
If ((ToInteger (Arg1) == 0x68))
{
    ARGS = Arg2
    ^^PC00.LPCB.EC.FDAT = One
    ^^PC00.LPCB.EC.FBUF = ((ARGS >> 0x00) & 0xFF)
    ^^PC00.LPCB.EC.FCMD = 0xC1
    ^^PC00.LPCB.EC.FDAT = 0x02
    ...                                        // 风扇 2/3/4 同理
}

If ((ToInteger (Arg1) == 0x69))
{
    ARGS = Arg2
    If ((ARGS & One))
    {
        ^^PC00.LPCB.EC.FDAT = 0xFF
        ^^PC00.LPCB.EC.FBUF = One
        ^^PC00.LPCB.EC.FCMD = 0xC1              // 风扇 1 回自动
    }
    If ((ARGS & 0x02)) { ... FBUF = 0x02 ... }  // ← 按位，传 0 = 什么都不做
}
```

## 5. 性能档：值域被固件关死在 0..3（DSDT:62466）

```asl
Case (0x19)
{
    If ((PSF4 & 0x04))
    {
        Local2 &= 0x7F
        If ((Local2 < 0x04))                    // ← 只有 0..3
        {
            EC.APRD = 1; EC.FDAT = 1
            EC.FBUF = APPM [Local2]             // ← 查表
            EC.FCMD = 0xD8
            EC.CPCM = Local2
        }
    }
}
```

`Name (APPM, Buffer (0x04) { 0x02, 0x03, 0x01, 0x00 })`（DSDT:5160）
→ 索引 0..3 对应写进 EC 的值 0x02 / 0x03 / 0x01 / 0x00（**非单调**）。

## 6. 风扇读数：24 位、高字节先（DSDT:61167）

```asl
EC.FDAT = 0x02; EC.FCMD = 0xC0; Stall (0x05)
Local1 = EC.FBF2                    // 高字节
EC.FDAT = 0x03; EC.FCMD = 0xC0; Stall (0x05)
Local2 = EC.FDAT                    // 低字节
Local0 = EC.FBF2                    // 中字节
Local0 = ((Local0 << 8) | Local1)
Local0 = ((Local0 << 8) | Local2)
```
