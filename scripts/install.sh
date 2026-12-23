#!/bin/sh
# 非 NixOS 通用安装：编译并安装 clevo_hotkeys，装 clevoctl
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)

echo "==> 编译内核模块"
make -C "$here/hotkeys"
echo "==> 安装模块到 /lib/modules/$(uname -r)/extra"
sudo install -D "$here/hotkeys/clevo_hotkeys.ko" \
  "/lib/modules/$(uname -r)/extra/clevo_hotkeys.ko"
sudo depmod -a

echo "==> 安装 clevoctl"
sudo install -Dm755 "$here/clevoctl/clevoctl.py" /usr/local/bin/clevoctl
sudo install -Dm755 "$here/scripts/probe-clevo.sh" /usr/local/bin/clevo-probe

echo "==> udev 规则（/dev/tuxedo_io 给 clevo 组）"
echo 'KERNEL=="tuxedo_io", MODE="0660", GROUP="clevo"' \
  | sudo tee /etc/udev/rules.d/60-clevo-control.rules >/dev/null
sudo groupadd -f clevo
sudo udevadm control --reload

cat <<'MSG'

装好了。下一步：
  1) sudo modprobe clevo_wmi tuxedo_io      # 风扇/性能档通道
  2) sudo modprobe clevo_hotkeys verbose=1  # 热键桥
  3) sudo dmesg -w | grep 事件              # 按 Fn 键标定
  4) 把标定结果写进 /etc/modprobe.d/clevo-hotkeys.conf：
     options clevo_hotkeys keymap="0x5d:KEY_F21,0x59:KEY_PROG1"
MSG
