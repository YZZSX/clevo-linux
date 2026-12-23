#!/bin/sh
# 一份源码，两个托管：GitHub（origin）+ Gitee（国内快）。
# 远端已配好（仓库里就带着）：
#   origin  https://github.com/YZZSX/clevo-linux
#   gitee   https://gitee.com/aviods/clevo-linux
# 每次提交完跑一次这个脚本，两边就一致了。允许偶发落后，不做后台镜像。
set -eu
branch=${1:-main}
for r in origin gitee; do
    if git remote | grep -qx "$r"; then
        printf '==> %s\n' "$r"
        git push "$r" "$branch"
    else
        printf '!! 没配 remote %s，跳过\n' "$r" >&2
    fi
done
printf '==> 两端 main：\n'
git ls-remote origin "$branch" | sed 's/^/    origin /'
git ls-remote gitee "$branch" | sed 's/^/    gitee  /'
