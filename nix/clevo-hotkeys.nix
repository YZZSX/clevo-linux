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
    runHook postInstall
  '';

  meta = {
    description = "Clevo/Insyde Fn 热键到 Linux input 的桥";
    license = lib.licenses.gpl2Only;
    platforms = lib.platforms.linux;
  };
}
