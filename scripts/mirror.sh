#!/bin/sh
# 一份源码，两个托管：Gitee 主仓 + GitHub 镜像
# 首次配置（一次即可）：
#   git remote add gitee  https://gitee.com/<你>/clevo-linux.git
#   git remote add github https://github.com/<你>/clevo-linux.git
# 之后每次提交完跑一次这个脚本，两边就一致了。
set -eu
branch=${1:-main}
for r in gitee github; do
    if git remote | grep -qx "$r"; then
        printf '==> %s\n' "$r"
        git push "$r" "$branch"
    else
        printf '!! 没配 remote %s，跳过\n' "$r" >&2
    fi
done
