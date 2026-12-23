{ lib
, stdenv
, fetchFromGitHub
, kernel
}:

# tuxedo-drivers：TUXEDO 自家的树外模块集。里面 clevo_wmi / clevo_acpi / tuxedo_io
# 这三个本来就是给 Clevo 模具写的（TUXEDO 机器就是 Clevo 准系统），
# 而且 clevo_wmi 只查 WMI GUID、不查 DMI 厂商串，所以非 TUXEDO 的 Clevo 也能用。
# 只有 tuxedo_keyboard / nb04 / nb05 那几支被 tuxedo_is_compatible() 门住（会 -ENODEV，无害）。
stdenv.mkDerivation (finalAttrs: {
  pname = "tuxedo-drivers";
  version = "4.26.1";

  src = fetchFromGitHub {
    owner = "tuxedocomputers";
    repo = "tuxedo-drivers";
    rev = "be20bb8a180ce265f0bf189e9f6e1046bdf908fb"; # 2026-12-17
    # 这个 hash 是 NAR 哈希（fetchTarball/fetchzip 认的那个），已用
    # builtins.fetchTarball 实测取过一次，不是 tarball 文件哈希。
    hash = "sha256-fxJEYDkN6ASyio0RJLC4kOVUeAKIPralYQsfLhZ8sCI=";
  };

  nativeBuildInputs = kernel.moduleBuildDependencies;

  # 顶层 Makefile 写的是 KDIR := /lib/modules/$(shell uname -r)/build
  # GNU make 里命令行赋值能盖掉 := 赋值，所以 KDIR= 传得进去。
  makeFlags = [
    "KDIR=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
    "KERNELRELEASE=${kernel.modDirVersion}"
  ];

  # 不用上游 `make install`：它会 `cp -r usr /`，而仓库里没有 usr/ 目录，必炸。
  installPhase = ''
    runHook preInstall
    make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
      M=$PWD \
      INSTALL_MOD_PATH=$out \
      DEPMOD=true \
      modules_install

    # 见 clevo-hotkeys.nix 同一处注释：nixpkgs 内核精简阶段要对 modules.order 里
    # 每个 <ko> 做 `cat <ko>.cer > modules.cer`。modules.order 记的是未压缩名，
    # 而 CONFIG_MODULE_COMPRESS_XZ 下落地是 .ko.xz，所以按「去掉 .xz 再拼 .cer」补。
    # 注意：Nix 缩进字符串里出现的美元花括号会被 Nix 当插值解析，
    # shell 侧的变量替换必须写成两个单引号紧跟美元花括号（见下一行）。
    find $out \( -name '*.ko' -o -name '*.ko.xz' \) | while read -r k; do
      : > "''${k%.xz}.cer"
    done

    runHook postInstall
  '';

  meta = {
    description = "TUXEDO/Clevo drivers (clevo_wmi, clevo_acpi, tuxedo_io, keyboard backlight, iTE RGB)";
    homepage = "https://github.com/tuxedocomputers/tuxedo-drivers";
    license = lib.licenses.gpl2Plus;
    platforms = lib.platforms.linux;
    # kernelOlderThan 不存在于 nixpkgs 的 kernel 属性里（会直接求值失败
    # attribute 'kernelOlderThan' missing），版本比较用 lib.versionOlder + kernel.version。
    broken = lib.versionOlder kernel.version "5.3";
  };
})
