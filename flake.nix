{
  description = "Clevo/蓝天模具 Linux 下的 EC 控制与 Fn 热键桥（clevoctl + clevo_hotkeys）";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs, ... }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f (import nixpkgs { inherit system; }));
    in
    {
      # NixOS 接入点：一条 imports 即可，选项是 services.clevo-control.*
      #   imports = [ inputs.clevo-linux.nixosModules.default ];
      nixosModules.default = ./nix/clevo-control.nix;
      nixosModules.clevo-control = ./nix/clevo-control.nix;

      packages = forAllSystems (pkgs: {
        # 用户态控制（风扇 / 性能档 / 背光 / 设备开关）
        clevoctl = pkgs.writeShellScriptBin "clevoctl" ''
          exec ${pkgs.python3}/bin/python3 ${./clevoctl/clevoctl.py} "$@"
        '';

        # 内核模块跟着调用方的内核走，所以用 pkgs.linuxPackages 而不是硬钉版本。
        # 单装：nix build .#clevo-hotkeys；DKMS 路线看 hotkeys/dkms.conf。
        clevo-hotkeys = pkgs.linuxPackages.callPackage ./nix/clevo-hotkeys.nix { };
        tuxedo-drivers = pkgs.linuxPackages.callPackage ./nix/tuxedo-drivers.nix { };

        default = self.packages.${pkgs.stdenv.hostPlatform.system}.clevoctl;
      });

      # 不用 flake 的发行版不受影响：install.sh / dkms.conf / scripts 仍是原来的路径。
    };
}
