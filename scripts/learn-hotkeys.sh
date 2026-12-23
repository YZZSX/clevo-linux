#!/bin/sh
# 标定热键：按一遍所有 Fn 组合，把 dmesg 里的 "事件 0xNN" 记下来
set -u
modprobe -r clevo_hotkeys 2>/dev/null
modprobe clevo_hotkeys verbose=1 || { echo "模块加载失败，先看 dmesg"; exit 1; }
echo "现在依次按：Fn+F1  Fn+3  Fn+Esc  Fn+F10  Fn+F11  Fn+2  Fn+1  Fn+Backspace"
echo "每按一个，下面会打一行；Ctrl-C 结束。"
echo
dmesg -w | grep --line-buffered "clevo_hotkeys: 事件"
