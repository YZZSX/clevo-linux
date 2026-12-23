{ lib, stdenv, kernel }:

# clevo_hotkeys 内核模块：Fn 组合键 -> input 事件
# 只依赖内核头（in-tree API），没有 out-of-tree 依赖。
stdenv.mkDerivation {
  pname = "clevo-hotkeys";
  version = "0.1.0";

  src = ../hotkeys;

  nativeBuildInputs = kernel.moduleBuildDependencies;

  makeFlags = [
    "KDIR=${kernel.dev}/lib/modules/${kernel.modDirVersion}/build"
  ];

  installPhase = ''
    runHook preInstall
    install -D clevo_hotkeys.ko \
      $out/lib/modules/${kernel.modDirVersion}/extra/clevo_hotkeys.ko

    # NixOS 在内核 dev/src 精简阶段会把 modules.order 里每个模块的 <ko>.cer
    # 拼进 modules.cer（nixpkgs pkgs/os-specific/linux/kernel/build.nix）。
    # 树外模块没有 .cer 会让那步 `cat` 直接失败，连带整个 toplevel/ISO 挂掉。
    #
    # 关键：modules.order 记的是**未压缩名**（xxx.ko），而内核若开了
    # CONFIG_MODULE_COMPRESS_XZ，落地文件是 xxx.ko.xz。所以 .cer 要按
    # 「去掉 .xz 再拼 .cer」生成，否则名字对不上，cat 依旧找不到。
    # 注意：Nix 缩进字符串里出现的美元花括号会被 Nix 当插值解析，
    # shell 侧的变量替换必须写成两个单引号紧跟美元花括号（见下一行）。
    find $out \( -name '*.ko' -o -name '*.ko.xz' \) | while read -r k; do
      : > "''${k%.xz}.cer"
    done

    runHook postInstall
  '';

  meta = {
    description = "Clevo/Insyde Fn 热键到 Linux input 的桥";
    license = lib.licenses.gpl2Only;
    platforms = lib.platforms.linux;
  };
}
