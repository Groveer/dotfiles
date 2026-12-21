#!/usr/bin/env bash
# config.sh 不变量测试：随机生成操作序列，每一步之后检查全部不变量。
# 与 tests/config.sh 的区别：那边是"某个 bug 的墓志铭"，这边是"正确性的边界"。
#
# 用法: bash tests/invariants.sh [轮数] [起始种子]
#
# 不变量
#   I1 uninstall（无范围）成功后：$HOME 下不存在任何指向 configs/ 的软链，缓存也不剩 link 记录
#      （备份目录里的历史副本不算；只剩“用户数据挡住 rmdir”的 dir 记录是允许的）
#   I2 缓存里每条 link 记录 == 一个存在且指向 configs/ 的软链
#   I3 缓存里每条 skip/dir 记录的路径形态合法，且路径唯一
#   I4 $HOME 下任何指向 configs/ 的软链都必须在缓存里有 link 记录（没有孤儿）
#   I5 install 幂等：同一状态再装一次，new_links == 0 且缓存字节不变
#   I6 用户数据永不被销毁：写入的标记串要么还在原位，要么在备份目录里
#   I7 configs/ 工作区不被任何命令改动
#   I8 dry-run 不改变 $HOME，也不改变缓存
#   I9 不存在的范围必须被拒绝（install/uninstall 退出码 1）
set -uo pipefail

rounds=${1:-40}
seed0=${2:-1}

repo_root=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
sb=$(mktemp -d "${TMPDIR:-/tmp}/dotsave-inv.XXXXXX")
trap 'rm -rf "$sb"' EXIT

cfg="$sb/repo/config.sh"
home="$sb/home"
bin="$sb/bin"
user="$sb/user"

fail=0
checks=0
fail_msg() {
    fail=$((fail + 1))
    printf '  FAIL [round %s op %s] %s\n' "${R:-?}" "${OP:-?}" "$1"
    if [[ -f $cache ]]; then printf '    缓存:\n'; sed 's/^/      /' "$cache"; fi
    printf '    HOME 下链接:\n'; home_links | sed 's/^/      /'
    local h
    for h in "${history[@]}"; do printf '    历史: %s\n' "$h"; done
    if [[ $2 == *$'\n'* || $3 == *$'\n'* ]]; then
        # 多行快照只打出差异行，否则日志会被刷屏
        diff <(printf '%s\n' "$3") <(printf '%s\n' "$2") | grep '^[<>]' | head -6 | sed 's/^/    /'
        printf '    (- 期望 / + 实际)\n'
    else
        printf '    期望: %s\n    实际: %s\n' "$2" "$3"
    fi
    [[ -n ${4:-} ]] && printf '    上下文: %s\n' "$4"
}
ck() { # ck <名称> <实际> <期望>
    checks=$((checks + 1))
    [[ $2 == "$3" ]] || fail_msg "$1" "$3" "$2"
}

# 精简的 configs/：覆盖全部三种决策（整目录链接 / 递归目录 / 未登记文件），跑得快
make_repo() {
    rm -rf "$sb/repo" "$home" "$bin" "$user"
    mkdir -p "$home" "$bin" "$user"
    mkdir -p "$sb/repo/configs/.config/niri" \
        "$sb/repo/configs/.config/noctalia" \
        "$sb/repo/configs/.pi/agent/prompts" \
        "$sb/repo/configs/.ssh" \
        "$sb/repo/configs/.local/bin" \
        "$sb/repo/configs/.config/nvim" \
        "$sb/repo/configs/.config/someapp"
    echo 'niri-conf' >"$sb/repo/configs/.config/niri/config.kdl"
    echo 'niri-extra' >"$sb/repo/configs/.config/niri/extra.kdl"
    echo 'noctalia' >"$sb/repo/configs/.config/noctalia/settings.json"
    echo 'zshrc' >"$sb/repo/configs/.zshrc"
    echo 'gitconfig' >"$sb/repo/configs/.gitconfig"
    echo 'agent' >"$sb/repo/configs/.pi/agent/AGENTS.md"
    echo 'apply' >"$sb/repo/configs/.pi/agent/prompts/apply.md"
    echo 'sshcfg' >"$sb/repo/configs/.ssh/config"
    echo 'startde' >"$sb/repo/configs/.local/bin/startde"
    echo 'nvimrc' >"$sb/repo/configs/.config/nvim/init.lua"
    echo 'unlisted' >"$sb/repo/configs/.config/someapp/unlisted.conf"
    cp "$repo_root/config.sh" "$sb/repo/config.sh"

    # 假命令：真的可执行文件。绝不伪造 bash —— 它会遮蔽真 bash，让所有断言静默通过
    for c in niri quickshell zsh git ssh pi nvim; do
        printf '#!/bin/sh\nexit 0\n' >"$bin/$c"
        chmod +x "$bin/$c"
    done
}

cache="$home/.cache/dotsave"
export PATH="$bin:/usr/bin:/bin:/usr/local/bin"

run() { # run [DOTSAVE_HOME=...] <args...>
    local env_home="$home"
    if [[ ${1:-} == DOTSAVE_HOME=* ]]; then
        env_home=${1#DOTSAVE_HOME=}
        shift
    fi
    DOTSAVE_HOME="$env_home" bash "$cfg" "$@" 2>&1
}
rc_of() {
    local env_home="$home"
    if [[ ${1:-} == DOTSAVE_HOME=* ]]; then
        env_home=${1#DOTSAVE_HOME=}
        shift
    fi
    DOTSAVE_HOME="$env_home" bash "$cfg" "$@" >/dev/null 2>&1
    echo $?
}

# --- 快照工具 ---------------------------------------------------------------
# 用 find + readlink 避免依赖 GNU 专属的 -printf，同时尽量控制子进程数量
tree_sig() { # 目录树签名：类型 + 路径 + 内容校验和 / 软链目标
    local d=$1
    [[ -d $d ]] || {
        echo MISSING
        return
    }
    (
        cd "$d" 2>/dev/null || exit 0
        find . -mindepth 1 -type l -print | while IFS= read -r f; do
            printf 'L %s -> %s\n' "$f" "$(readlink "$f")"
        done
        find . -mindepth 1 -type d -print | while IFS= read -r f; do
            printf 'D %s\n' "$f"
        done
        find . -mindepth 1 -type f -exec cksum {} + | sort
    ) | LC_ALL=C sort
}

home_links() { # $HOME 下所有指向 configs/ 的软链（不含备份目录里的历史副本）：绝对路径，排序
    find "$home" -path "$home/.cache/dotsave-backup" -prune -o -type l -print 2>/dev/null |
        while IFS= read -r p; do
            printf '%s\t%s\n' "$p" "$(readlink "$p" 2>/dev/null || true)"
        done |
        awk -F'\t' -v p="$sb/repo/configs/" 'index($2, p) == 1 { print $1 }' |
        LC_ALL=C sort
}

cache_links() { # 缓存里的 link 记录路径
    [[ -f $cache ]] || return 0
    grep '^link'$'\t' "$cache" 2>/dev/null | cut -f2- | LC_ALL=C sort
}
cache_link_count() { # 缓存里 link 记录的条数（grep -c 无匹配时返回 0 但退出码非零，不能写成 || echo 0）
    local n=0
    [[ -f $cache ]] && n=$(grep -c '^link'$'\t' "$cache" 2>/dev/null) || n=0
    printf '%s' "$n"
}
cache_dirs() { grep '^dir'$'\t' "$cache" 2>/dev/null | cut -f2- | LC_ALL=C sort; }

# --- 不变量检查 -------------------------------------------------------------
# 外部改动（用户手工建/删软链）会让缓存合法地过时：那些路径的 link 记录暂时不等价。
# 把它们记下来，I2 在“已知陈旧”的路径上放行；全量 install 之后必须严格通过（那时已全部重算）。
declare -A stale_paths=()
strict_i2=0
note_stale() { # 把“缓存有记录但已不是受管链接”的路径记为已知陈旧
    local p
    while IFS= read -r p; do
        [[ -n $p ]] && stale_paths[$p]=1
    done < <(comm -13 <(home_links) <(cache_links))
}
check_all_strict() { strict_i2=1; check_all; strict_i2=0; }
check_all() {
    local links recorded stale bad_state dup
    # I2 缓存里的 link 记录都对应真实的、指向 configs/ 的软链（反之由 I4 管）
    if ((strict_i2)); then
        bad_state=$(comm -13 <(home_links) <(cache_links) | tr '\n' ' ')
    else
        bad_state=$(comm -13 <(home_links) <(cache_links) | while IFS= read -r p; do
            [[ -n $p && -z ${stale_paths[$p]+x} ]] && printf '%s ' "$p"
        done)
    fi
    ck 'I2 缓存 link 记录都对应指向 configs/ 的软链' "$bad_state" ''

    # I4 没有孤儿链接：HOME 下指向 configs/ 的软链必须都有记录
    stale=$(comm -23 <(home_links) <(cache_links) | tr '\n' ' ')
    ck 'I4 不存在未被记录的链接' "$stale" ''

    # I3 缓存格式：路径唯一、状态合法、绝对路径
    if [[ -f $cache ]]; then
        dup=$(grep -v '^#' "$cache" | cut -f2- | LC_ALL=C sort | uniq -d | tr '\n' ' ')
        ck 'I3 缓存里没有重复路径' "$dup" ''
        bad_state=$(grep -v '^#' "$cache" | grep -v '^\(link\|skip\|dir\)'$'\t' | tr '\n' ' ')
        ck 'I3 缓存状态只有 link/skip/dir' "$bad_state" ''
        bad_state=$(grep -v '^#' "$cache" | cut -f2- | grep -v "^$home" | tr '\n' ' ')
        ck 'I3 缓存路径都在 $HOME 下' "$bad_state" ''
        # dir 记录必须还是“真实目录”（被删掉或被换成软链后都不该再留着）
        bad_state=$(cache_dirs | while IFS= read -r p; do [[ -z $p || (-d $p && ! -L $p) ]] || printf '%s ' "$p"; done)
        ck 'I3 dir 记录都还是真实目录' "$bad_state" ''
    fi
}

# 用户/仓库自己改动文件系统之后：缓存允许暂时陈旧（下一个命令必须修复），
# 但"存在未记录的链接"和"用户数据被销毁"任何时候都不允许
check_external() {
    note_stale
    ck 'I4 不存在未被记录的链接' "$(comm -23 <(home_links) <(cache_links) | tr '\n' ' ')" ''
    check_no_repo_change
    ck 'I6 用户数据未被销毁' "$(marker_survives)" ''
}

check_no_repo_change() { # I7：与本次操作前的快照比对
    local sig
    sig=$(tree_sig "$sb/repo/configs")
    ck 'I7 configs/ 工作区未被命令改动' "$sig" "$op_repo_sig"
}
snap_repo() { op_repo_sig=$(tree_sig "$sb/repo/configs"); }

# --- 用户数据标记（I6） -----------------------------------------------------
marker_no=0
write_user_file() { # <相对 $HOME 的路径>，写入唯一标记串
    marker_no=$((marker_no + 1))
    local path="$home/$1" mark="MARKER-$marker_no-$RANDOM"
    mkdir -p "$(dirname "$path")"
    printf '%s\n' "$mark" >"$path"
    printf '%s\n' "$mark" >>"$sb/markers"
}
marker_survives() { # 标记串必须还在原位（$home 或用户自己的目录）或备份里
    local mark path
    while IFS= read -r mark; do
        [[ -n $mark ]] || continue
        if ! grep -rqs -- "$mark" "$home" "$user" "$home/.cache/dotsave-backup" 2>/dev/null; then
            printf '%s ' "$mark"
        fi
    done <"$sb/markers"
}

# --- 随机操作 ---------------------------------------------------------------
SCOPES=('' '.pi' '.ssh' '.config/niri' '.config' '.local' '.zshrc' '.gitconfig' '.config/niri/config.kdl')
random_scope() {
    local n=$((RANDOM % ${#SCOPES[@]}))
    printf '%s' "${SCOPES[$n]}"
}

op_install() {
    local scope
    scope=$(random_scope)
    if [[ -z $scope ]]; then run install >/dev/null; else run install "$scope" >/dev/null; fi
    OP="install $scope rc=$?"
    # 全量 install 会把缓存里所有记录重算一遍，I2 必须严格成立；带范围时范围外允许陈旧
    if [[ -z $scope ]]; then check_all_strict; else check_all; fi
    check_no_repo_change
    ck 'I6 用户数据未被销毁' "$(marker_survives)" ''
    idempotent "$scope"
}

op_uninstall() {
    local scope
    scope=$(random_scope)
    if [[ -z $scope ]]; then run uninstall >/dev/null; else run uninstall "$scope" >/dev/null; fi
    OP="uninstall $scope rc=$?"
    check_all
    check_no_repo_change
    ck 'I6 用户数据未被销毁' "$(marker_survives)" ''
    if [[ -z $scope ]]; then
        ck 'I1 全量 uninstall 后无残留链接' "$(home_links | tr '\n' ' ')" ''
    fi
}

op_dry_run() {
    local before_home before_cache
    before_home=$(tree_sig "$home")
    before_cache=$([[ -f $cache ]] && cksum <"$cache" || echo none)
    run dry-run >/dev/null
    OP="dry-run rc=$?"
    ck 'I8 dry-run 不改 $HOME' "$(tree_sig "$home")" "$before_home"
    ck 'I8 dry-run 不改缓存' "$([[ -f $cache ]] && cksum <"$cache" || echo none)" "$before_cache"
    check_no_repo_change
}

op_restore() {
    local backups b scope
    backups=$(find "$home/.cache/dotsave-backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | LC_ALL=C sort)
    [[ -n $backups ]] || return 0
    b=$(printf '%s\n' "$backups" | tail -1)
    scope=$(random_scope)
    if [[ -z $scope ]]; then run restore "$b" >/dev/null; else run restore "$b" "$scope" >/dev/null; fi
    OP="restore $(basename "$b") $scope rc=$?"
    check_all
    check_no_repo_change
    ck 'I6 用户数据未被销毁' "$(marker_survives)" ''
}

op_prune() {
    local n
    # prune 的目的就是删除备份，所以 I6 只能在 prune 之前检查
    ck 'I6 prune 之前用户数据完好' "$(marker_survives)" ''
    n=$((RANDOM % 2 + 1))
    run prune "$n" >/dev/null
    OP="prune $n rc=$?"
    check_all
    check_no_repo_change
    local kept
    kept=$(find "$home/.cache/dotsave-backup" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)
    ((kept <= n)) || fail_msg 'prune 保留数量' "<= $n" "$kept"
    checks=$((checks + 1))
    # prune 删备份是合法的：只存在备份里的标记从此不再追查
    local mark
    while IFS= read -r mark; do
        [[ -n $mark ]] || continue
        grep -rqs -- "$mark" "$home" "$user" 2>/dev/null || printf '%s\n' "$mark" >>"$sb/dropped"
    done <"$sb/markers"
    if [[ -f $sb/dropped ]]; then
        grep -vxF -f "$sb/dropped" "$sb/markers" >"$sb/markers.new" 2>/dev/null || :
        mv -f "$sb/markers.new" "$sb/markers"
        rm -f "$sb/dropped"
    fi
}

# 外部改动：用户手工建文件/软链、删链接、删仓库文件、增删假命令
op_user_file() {
    # 注意：往 ~/.config/niri（整目录软链）里写文件等于写进仓库，那是 dotfiles 的固有语义，
    # 不是脚本缺陷；所以这里只往"没有被整体链接"的位置写
    write_user_file ".local/share/user-$marker_no.conf"
    OP='user 在受管目录里写文件'
    check_external
}

op_user_symlink() {
    marker_no=$((marker_no + 1))
    local mark="MARKER-$marker_no-$RANDOM" src="$user/link-$marker_no"
    printf '%s\n' "$mark" >"$src"
    mkdir -p "$home/.config"
    rm -f "$home/.zshrc"
    MSYS=winsymlinks:nativestrict ln -s "$src" "$home/.zshrc" 2>/dev/null ||
        cp "$src" "$home/.zshrc"
    OP='user 自建 ~/.zshrc 软链'
    check_external
}

op_delete_link() {
    local l
    l=$(home_links | head -1)
    [[ -n $l ]] || return 0
    rm -f "$l"
    OP="用户删掉了链接 $l"
    check_external
}

op_repo_change() {
    local what
    what=$((RANDOM % 3))
    case $what in
    0) echo "new-$RANDOM" >"$sb/repo/configs/.config/niri/new-$RANDOM.kdl" ;;
    1) rm -f "$sb/repo/configs/.config/noctalia/settings.json" ;;
    2) echo 'extra' >"$sb/repo/configs/.bashrc" ;;
    esac
    OP="仓库变动 case=$what"
    snap_repo
    check_external
}

op_toggle_cmd() {
    local c
    c=$((RANDOM % 2)) && c=quickshell || c=niri
    if [[ -x $bin/$c ]]; then rm -f "$bin/$c"; else printf '#!/bin/sh\n' >"$bin/$c"; chmod +x "$bin/$c"; fi
    OP="切换假命令 $c"
    check_external
}

op_bad_scope() {
    local rc
    rc=$(rc_of install .nosuch)
    OP="install .nosuch rc=$rc"
    ck 'I9 不存在的范围必须报错' "$rc" '1'
    rc=$(rc_of uninstall .nosuch)
    OP="uninstall .nosuch rc=$rc"
    # 没有缓存时 uninstall 无事可做（no dot cache），不算错误
    [[ -f $cache ]] && ck 'I9 uninstall 不存在的范围必须报错' "$rc" '1'
    check_all
}

# I5 install 幂等：缓存字节不变 + new_links == 0
idempotent() { # idempotent <scope>：同一个范围再跑一次必须什么都不做
    local scope=${1:-} before after out
    [[ -f $cache ]] || return 0
    before=$(cksum <"$cache")
    if [[ -z $scope ]]; then out=$(run install | tail -1); else out=$(run install "$scope" | tail -1); fi
    OP="幂等 install: $out"
    after=$(cksum <"$cache")
    ck 'I5 重复 install 缓存不变' "$after" "$before"
    ck 'I5 重复 install 不新建链接' "$(printf '%s' "$out" | grep -o '[0-9]* new link')" '0 new link'
    check_all
    check_no_repo_change
}

OPS=(op_install op_install op_uninstall op_dry_run op_restore op_prune
    op_user_file op_user_symlink op_delete_link op_repo_change op_toggle_cmd op_bad_scope)

: >"$sb/markers"
OP=start
history=()
for ((r = 1; r <= rounds; r++)); do
    R=$r
    make_repo
    : >"$sb/markers"
    stale_paths=()
    # 每轮用确定性种子：失败可以用同一个种子复现
    RANDOM=$((seed0 + r * 977))
    history=()
    snap_repo
    for ((i = 0; i < 8; i++)); do
        op=${OPS[$((RANDOM % ${#OPS[@]}))]}
        snap_repo
        "$op"
        history+=("$op: $OP")
    done
    # 收尾：全量安装会把所有陈旧记录重算一遍，此时 I2 必须严格成立
    run install >/dev/null 2>&1
    OP='收尾全量 install'
    check_all_strict
    check_no_repo_change
    # 收尾：全量卸载必须回到干净状态
    run uninstall >/dev/null 2>&1
    OP='收尾全量 uninstall'
    ck 'I1 收尾后无残留链接' "$(home_links | tr '\n' ' ')" ''
    # 缓存允许保留“用户数据挡住 rmdir”的 dir 记录，但绝不能剩 link 记录
    ck 'I1 收尾后缓存无 link 记录' "$(cache_link_count)" '0'
    check_no_repo_change
    printf '.'
done
printf '\n\n%d checks, %d failed\n' "$checks" "$fail"
((fail == 0))
