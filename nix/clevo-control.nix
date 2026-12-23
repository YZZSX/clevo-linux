{ config, lib, pkgs, ... }:

# Clevo EC 控制模块：把手册（Clevo PC50 系列，附录 B）里的
#   Power Modes / Fan Speed / LED Keyboard / 摄像头·飞行模式·触控板开关
# 接到 Linux 上。通道 = tuxedocomputers/tuxedo-drivers 的 clevo_wmi + tuxedo_io。
#
# 没上机验证过（写这文件的机器没有 DRM/没有 Clevo EC），先跑 scripts/probe-clevo.sh。

let
  cfg = config.services.clevo-control;

  clevoctl = pkgs.writeShellScriptBin "clevoctl" ''
    exec ${pkgs.python3}/bin/python3 ${../clevoctl/clevoctl.py} "$@"
  '';

  # 用户态风扇曲线：读 hwmon 最高温 -> 查表 -> 写 EC。
  # 注意：EC 固件在它认为过热时会覆盖这个值（手册 B-3 原文也这么写），属预期行为。
  fanCurveScript = pkgs.writeShellScript "clevo-fancurve" ''
    set -u
    POINTS="${cfg.fanCurve.points}"
    INTERVAL=${toString cfg.fanCurve.interval}
    HWMON_GLOB="/sys/class/hwmon/hwmon*/temp*_input"

    max_temp() {
      local t=0 v
      for f in $HWMON_GLOB; do
        [ -r "$f" ] || continue
        v=$(cat "$f" 2>/dev/null) || continue
        v=$((v / 1000))
        [ "$v" -gt "$t" ] && t=$v
      done
      echo "$t"
    }

    while :; do
      T=$(max_temp)
      if [ "$T" -eq 0 ]; then sleep "$INTERVAL"; continue; fi
      # 取表里最后一个 th <= T 的 pct
      PCT=$(printf '%s\n' $POINTS | awk -F: -v t="$T" '
        { if (t >= $1) p = $2 } END { print (p == "" ? 0 : p) }')
      ${clevoctl}/bin/clevoctl fan set "$PCT" >/dev/null 2>&1 || true
      sleep "$INTERVAL"
    done
  '';
in
{
  options.services.clevo-control = {
    enable = lib.mkEnableOption "Clevo EC 控制（风扇 / 性能档 / 键盘背光 / Fn 设备开关）";

    kernelModules = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "clevo_wmi" "tuxedo_io" ];
      description = ''
        要加载的模块。WMI 通道不通的机器改用 [ "clevo_acpi" "tuxedo_io" ]。
        两者不要同时加载（都注册 clevo_interface，谁先谁生效，容易看花眼）。
      '';
    };

    extraGroups = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "yzzsx" ];
      description = "加进 clevo 组、可以免 sudo 跑 clevoctl 的普通用户。";
    };

    hotkeys = {
      enable = lib.mkEnableOption "clevo_hotkeys 内核模块（把 Fn 组合键接进 input 层）";

      keymap = lib.mkOption {
        type = lib.types.str;
        default = "";
        example = "0x5d:KEY_F21,0x59:KEY_PROG1";
        description = ''
          事件码 -> 按键的映射。事件码没有公开文档，先留空、开 verbose 按一遍，
          从 dmesg 里抄（scripts/learn-hotkeys.sh）。
        '';
      };
    };

    fanCurve = {
      enable = lib.mkEnableOption "开机跑用户态风扇曲线（会顶掉 EC 自动策略）";
      points = lib.mkOption {
        type = lib.types.str;
        default = "30:0 55:30 65:45 75:65 85:85 95:100";
        description = "“温度百分比:风扇百分比”的空格分隔表，从小到大。";
      };
      interval = lib.mkOption {
        type = lib.types.int;
        default = 5;
        description = "采样间隔（秒）。别设太小，EC 写入后有 100ms 落盘延迟。";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # callPackage 会把这个包集里的 kernel 自动塞进 derivation
    boot.extraModulePackages = [
      (config.boot.kernelPackages.callPackage ./tuxedo-drivers.nix { })
    ] ++ lib.optional cfg.hotkeys.enable
      (config.boot.kernelPackages.callPackage ./clevo-hotkeys.nix { });

    boot.kernelModules = cfg.kernelModules
      ++ lib.optional cfg.hotkeys.enable "clevo_hotkeys";

    # clevo_acpi 也绑 CLV0001/装通知处理器，和 clevo_hotkeys 抢，屏蔽掉
    boot.blacklistedKernelModules = lib.optional cfg.hotkeys.enable "clevo_acpi";

    boot.extraModprobeConfig = lib.optionalString (cfg.hotkeys.enable && cfg.hotkeys.keymap != "")
      ''options clevo_hotkeys keymap="${cfg.hotkeys.keymap}"'';

    # /dev/tuxedo_io 默认 root:root 0600，给个组让普通用户能读写
    services.udev.extraRules = ''
      KERNEL=="tuxedo_io", MODE="0660", GROUP="clevo"
    '';
    users.groups.clevo = { };
    users.users = lib.genAttrs cfg.extraGroups (_: { extraGroups = [ "clevo" ]; });

    environment.systemPackages = [ clevoctl pkgs.python3 ];

    systemd.services.clevo-fancurve = lib.mkIf cfg.fanCurve.enable {
      description = "Clevo 用户态风扇曲线（顶掉 EC 自动策略）";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      serviceConfig = {
        ExecStart = "${fanCurveScript}";
        Restart = "always";
        RestartSec = 3;
      };
    };
  };
}
