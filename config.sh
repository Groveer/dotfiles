#!/usr/bin/env bash
# 用法: ./config.sh <install|uninstall|dry-run|restore|prune> [范围...]
#   ./config.sh install                          # 全量链接 configs/ 到 $HOME
#   ./config.sh install .pi                      # 只处理 configs/.pi（Windows 上建议始终带范围）
#   ./config.sh install .pi .ssh                 # 可指定多个范围
#   ./config.sh install .config/niri/config.kdl  # 范围可以精确到单个文件
#   ./config.sh dry-run .pi                      # 预演，不落盘
#   ./config.sh uninstall .pi                    # 只回滚 .pi 范围内的链接
#   ./config.sh prune                            # 只保留最近一次备份
#   ./config.sh prune 3                          # 保留最近 3 次备份
#   ./config.sh restore ~/.cache/dotsave-backup/20261219-044850-626  # 把某次备份放回原位

set -euo pipefail
shopt -s nullglob dotglob

# uname 只 fork 一次：link_force 每个链接都会问一次，Windows 上每次 fork 约 30ms
_is_windows=""
is_windows() {
    if [[ -z $_is_windows ]]; then
        case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) _is_windows=1 ;; *) _is_windows=0 ;; esac
    fi
    [[ $_is_windows == 1 ]]
}

# Windows 的 Git Bash 里 $HOME 有时指向 C:\Users\<user>，而实际用户目录在别的盘
# （例如 D:\guo）。优先用 Windows 自己给的 USERPROFILE，再退回 HOME。
# DOTSAVE_HOME 可显式覆盖（测试、以及临时安装到别处时使用）。
resolve_home() {
    local candidate real
    if [[ -n ${DOTSAVE_HOME:-} ]]; then
        [[ -d $DOTSAVE_HOME ]] || return 1
        cd -P "$DOTSAVE_HOME" && pwd -P
        return $?
    fi
    if is_windows; then
        for candidate in "${USERPROFILE:-}" "${HOMEDRIVE:-}${HOMEPATH:-}" "${HOME:-}"; do
            [[ -n $candidate && -d $candidate ]] || continue
            real=$(cd -P "$candidate" 2>/dev/null && pwd -P) || continue
            printf '%s\n' "$real"
            return 0
        done
        return 1
    fi
    [[ -n ${HOME:-} && -d $HOME ]] || return 1
    cd -P "$HOME" && pwd -P
}

HOME_ORIG=${HOME:-}
HOME=$(resolve_home) || {
    printf 'error: cannot resolve the home directory (tried DOTSAVE_HOME, USERPROFILE, HOMEDRIVE+HOMEPATH, HOME)\n' >&2
    exit 1
}
export HOME

cur_path=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) # 仓库根目录，与当前工作目录无关
dot_cache="$HOME/.cache/dotsave"                              # 目标始终是解析后的 $HOME（Linux: /home/xxx，Windows Git Bash: /d/guo）
backup_root="$HOME/.cache/dotsave-backup"                     # install 覆盖掉的原有配置放这里，不会被删除
config_root="$cur_path/configs"
# 每次 install 使用独立的备份目录，历史备份不会被覆盖
backup_dir="$backup_root/$(date +%Y%m%d-%H%M%S)-$$"
backup_dir_created=0
# restore 遇到的非托管软链挪到这里，不能放进 backup_root：否则下次 restore 会把隔离区当成备份内容还原
quarantine_root="$HOME/.cache/dotsave-quarantine"
quarantine_dir="$quarantine_root/$(basename "$backup_dir")"
# 没有 DOTSAVE_HOME 时，Windows 下 HOME 可能被解析成别的盘：显式告诉用户最终用的是哪里
if [[ -z ${DOTSAVE_HOME:-} && -n ${HOME_ORIG:-} && $HOME_ORIG != "$HOME" ]]; then
    printf 'note: HOME resolved to %s (was %s)\n' "$HOME" "$HOME_ORIG" >&2
fi

target_filters=()
dry_run=0

# restore 自己解析参数（第一个参数是备份目录，不是 configs/ 范围）
if [[ ${1:-} != restore ]]; then
    for arg in "${@:2}"; do
        while [[ $arg == ./* ]]; do arg=${arg#./}; done
        arg=${arg#configs/}
        while [[ $arg == ./* ]]; do arg=${arg#./}; done
        while [[ $arg == */ ]]; do arg=${arg%/}; done
        [[ -z $arg ]] && continue
        if [[ $arg == . || $arg == configs ]]; then
            # 语义上等价于不带范围，但 uninstall . 会删掉全部链接，必须显式提示
            printf 'note: "%s" means all of configs/\n' "$arg" >&2
            continue
        fi
        target_filters+=("$arg")
    done
fi

# 相对 configs/ 的路径（文件或目录）-> 需要存在的命令
declare -A dict=(
    # desktop environment
    [".config/niri"]=niri
    [".config/wayfire"]=wayfire
    [".local"]=bash
    [".config/libinput-gestures.conf"]=niri
    [".config/MangoHud"]=mangohud
    [".config/swaylock"]=swaylock
    [".config/dunst"]=dunst
    [".config/waybar"]=waybar
    [".config/rofi"]=rofi
    [".config/nwg-look"]=nwg-look
    [".config/xsettingsd"]=nwg-look
    [".config/gtk-3.0"]=nwg-look
    [".config/gtk-4.0"]=nwg-look
    [".gtkrc-2.0"]=nwg-look
    [".config/swayidle"]=swayidle
    [".config/noctalia"]=quickshell
    [".profile"]=bash
    # tools
    [".config/nvim"]=nvim
    [".editorconfig"]=nvim
    [".config/alacritty"]=alacritty
    [".config/mpv"]=mpv
    [".config/kitty"]=kitty
    [".config/ghostty"]=ghostty
    [".config/fastfetch"]=fastfetch
    [".zshrc"]=zsh
    [".ssh"]=ssh
    [".gitconfig"]=git
    [".gitignore"]=git
    [".config/fish"]=fish
    [".config/starship.toml"]=starship
    [".gdb"]=gdb
    [".gdbinit"]=gdb
    [".pip"]=pip
    [".pi"]=pi
    [".config/uv"]=uv
    [".npmrc"]=npm
    [".cargo"]=rustup
    [".config/chrome-flags.conf"]=google-chrome-stable
    [".config/chromium-flags.conf"]=chromium
    [".config/codium-flags.conf"]=codium
    [".config/microsoft-edge-stable-flags.conf"]=microsoft-edge-stable
    [".config/sccache"]=sccache
    [".config/nix"]=nix
    [".config/home-manager"]=nix
)

# 这些目录下只有配置文件，但整目录链接会盖掉 $HOME 里的用户数据
# （例如 ~/.cargo/registry、~/.ssh/id_*、~/.local/share），因此只递归进去按文件链接
# 注意：Windows 上的 Git Bash 会把 $HOME/.local/bin 本身放进 PATH，那里的软链根本执行不了，
# 所以 is_recurse_dir 在 Windows 上还会跳过 .local
recurse_dirs=(".cargo" ".ssh" ".pip" ".pi" ".local")

# Windows 上完全不碰 ~/.local：它在 Git Bash 里没有任何作用（PATH 上的 ~/.local/bin 不认软链，
# 且 $HOME 可能被解析到别的盘），只会把用户的 ~/.local/share、~/.local/state 搅在一起。
# 调用方按“不适用”处理：不入缓存、不计数、不报 missing
win_skip_roots=(".local")

not_applicable() {
    local rel=$1 dir
    is_windows || return 1
    for dir in "${win_skip_roots[@]}"; do
        [[ $rel == "$dir" || $rel == "$dir"/* ]] && return 0
    done
    return 1
}

declare -A cmd_ok=()
declare -A recorded=()
declare -A created_seen=()
declare -a created_dirs=()   # 本次 install 新建的目录，写进缓存，卸载时只清理这些
declare -a prev_lines=()     # 缓存里的旧条目（原样保留，用于合并）
declare -a carry_lines=()    # 旧条目排队区：restore_walk 跑完后再按实际状态写回
declare -A carry_seen=()     # 排队去重
declare -A link_target_map=() # $HOME 下现有软链的批量指向表（见 build_link_target_map）
cache_tmp=""                 # 正在写的临时缓存
cache_out="$dot_cache"
lock_dir=""                 # install/uninstall 的运行锁，防止并发写同一份缓存
current_tmp=""               # 正在创建的临时软链
# 批量建链：Windows 上每个 ln 约 50ms，同一目录下几十个文件分一次建能省一半以上
pending_dst=()
pending_src=()
pending_parent=""
# 批量建目录：多个 mkdir 合并成一条（Windows 上每次 fork 约 25ms）
pending_dirs=()
installing=0
new_links=0
skipped=0                  # 本次运行因缺少命令而跳过的项
skipped_blocked=0          # 本次运行因父路径被非目录挡住而跳过的项
restore_src=""
restored=0
restore_skipped=0          # restore 时因目标已存在普通文件而被跳过的项
restoring=0                # restore 正在重写缓存（中途失败同样要保留已恢复的记录）
in_exit=0                  # 已经进入 on_exit：此时不能再 exit，否则收尾被跳过

die() {
    printf 'error: %s\n' "$*" >&2
    # 退出阶段再 exit 会跳过缓存落地/删锁/清临时文件，已建好的链接就成了孤儿
    ((in_exit)) && return 1
    exit 1
}

# 把 src 移动到精确路径 dst（替换已有文件/软链，而不是在目标为目录软链时移进目录）。
# GNU 的 -T 选项在 BSD/macOS 不存在；先拒绝真实目录、移除指向目录的软链，再普通 mv -f。
move_force() {
    local src=$1 dst=$2
    if [[ -d $dst && ! -L $dst ]]; then
        return 1
    fi
    if [[ -L $dst && -d $dst ]]; then
        rm -f "$dst" || return 1
    fi
    mv -f "$src" "$dst"
}

# 缓存格式：首行 "# root=<configs 根>"，其余每行 "<状态>\t<绝对路径>"
#   link  已创建的软链
#   skip  已登记但当前条件不满足（缺少对应命令）
#   dir   install 时为某个链接新建的父目录
parse_entry() {
    local line=$1
    if [[ $line == *$'\t'* ]]; then
        _entry_state=${line%%$'\t'*}
        _entry_path=${line#*$'\t'}
    else
        _entry_state=link # 兼容旧格式：只有路径
        _entry_path=$line
    fi
}

on_exit() {
    local rc=$?
    trap - EXIT
    in_exit=1
    # 先把还在内存里的批次落地：否则已建好的链接会没有记录。
    # 这三步允许失败（die 在这里降级成 return 1），失败也不能挡住后面的缓存落地与删锁
    ((rc == 0 || installing || restoring)) && { flush_dirs || true; }
    ((rc == 0 || installing || restoring)) && { flush_links || true; }
    # restore 中途失败时，还没被 restore 动过的旧条目也要落盘，否则缓存里会少记录
    ((rc == 0 || installing || restoring)) && { flush_carry || true; }
    [[ -n ${current_tmp:-} ]] && rm -f "$current_tmp"
    [[ -n ${lock_dir:-} ]] && rm -rf "$lock_dir"
    if [[ -n ${cache_tmp:-} && -f ${cache_tmp:-/dev/null} ]]; then
        if ((rc != 0 && (installing || restoring))); then
            # 安装/恢复中途失败：已建好的链接必须留下记录，否则 uninstall 无从清理
            record_created_dirs
            if move_force "$cache_tmp" "$dot_cache" 2>/dev/null; then
                printf 'note: partial %s recorded in %s\n' "$([[ $restoring == 1 ]] && echo restore || echo install)" "$dot_cache" >&2
                printf 'note: run "%s" uninstall to roll back\n' "${0##*/}" >&2
            else
                printf 'warning: could not preserve partial cache %s\n' "$cache_tmp" >&2
            fi
        else
            rm -f "$cache_tmp"
        fi
    fi
    exit "$rc"
}
trap on_exit EXIT
# 把信号转成 exit，让 EXIT trap 有机会写下已建链接的记录（否则缓存里的旧条目会成为孤儿）
# 注意：bash 会等当前前台命令结束后才处理 trap，所以 SIGINT 往往发生在整个 install 完成之后
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# 批量建链：目标都不存在时，同一父目录的链接可以一条 ln 建完（55 个逐个建 1.5s → 9 条 200ms）
# 所有链接的 basename 与源文件相同（rel 一致），所以 ln src... <父目录>/ 的语义正确
flush_links() {
    local n=${#pending_dst[@]} i dst src failed=""
    ((n > 0)) || return 0
    # 建链接之前必须先把攒下的目录落地，否则 ln 的目标目录还不存在
    flush_dirs || return 1
    if is_windows; then
        MSYS=winsymlinks:nativestrict ln -sfn -- "${pending_src[@]}" "$pending_parent/" 2>/dev/null || true
    else
        ln -sfn -- "${pending_src[@]}" "$pending_parent/" 2>/dev/null || true
    fi
    # 校验是纯内建（-L / -ef），不额外 fork；失败的那批不能留下半成品
    for ((i = 0; i < n; i++)); do
        dst=${pending_dst[i]}
        src=${pending_src[i]}
        if [[ ! -L $dst || ! $dst -ef $src ]]; then
            failed=$dst
            break
        fi
    done
    if [[ -n $failed ]]; then
        rm -f -- "${pending_dst[@]}"
        pending_dst=()
        pending_src=()
        pending_parent=""
        die "symlink was not created as a real link (enable Windows Developer Mode?): $failed"
        return 1
    fi
    for ((i = 0; i < n; i++)); do
        dst=${pending_dst[i]}
        new_links=$((new_links + 1))
        record link "$dst"
        printf 'linked %s -> %s\n' "$dst" "${pending_src[i]}"
    done
    pending_dst=()
    pending_src=()
    pending_parent=""
}

# Windows 的 Git Bash 里直接 ln -s 会退化成文件副本；nativestrict 才会生成真正的符号链接
link_force() {
    local src=$1 dst=$2
    if is_windows; then
        MSYS=winsymlinks:nativestrict ln -sfn -- "$src" "$dst"
    else
        ln -sfn -- "$src" "$dst"
    fi
}

# 只有“磁盘上真的存在一个可执行文件”才算安装了该工具。
# 不能只看 command -v：它也会命中 shell 内建命令、别名和函数（例如 [ 返回 "["），
# 那样会把只装了 bash 的机器误判成“装了 cargo”。
# 这里直接扫 PATH，避免每个命令 fork 一次 command -v（Windows 上每次约 20ms，几十个命令就是 1 秒）
IFS=: read -ra _path_dirs <<<"${PATH:-}"
_path_exts=("" .exe .cmd .bat) # Windows 上 command -v tool 会命中 tool.exe / tool.cmd
have_cmd() {
    local cmd=$1 dir ext p
    if [[ -z ${cmd_ok[$cmd]+x} ]]; then
        cmd_ok[$cmd]=0
        if [[ $cmd == */* ]]; then
            [[ -f $cmd && -x $cmd ]] && cmd_ok[$cmd]=1
        else
            for dir in "${_path_dirs[@]}"; do
                [[ -n $dir ]] || continue
                for ext in "${_path_exts[@]}"; do
                    p="$dir/$cmd$ext"
                    [[ -f $p ]] || continue
                    # .cmd/.bat 只在 Windows 的 Git Bash 下免执行位（实测 npm.cmd 是 -rw-r--r--）；
                    # POSIX 上仍按普通文件要求可执行位
                    if [[ -x $p ]] || { is_windows && [[ $ext == .cmd || $ext == .bat ]]; }; then
                        cmd_ok[$cmd]=1
                        break 2
                    fi
                done
            done
        fi
    fi
    [[ ${cmd_ok[$cmd]} == 1 ]]
}

# 范围过滤：空 = 全部；否则处理任一 configs/<范围> 及其子项
in_scope() {
    local rel=$1 scope
    ((${#target_filters[@]} == 0)) && return 0
    for scope in "${target_filters[@]}"; do
        [[ $rel == "$scope" || $rel == "$scope"/* ]] && return 0
    done
    return 1
}

# 递归时判断是否需要进入该子树：要么在范围内，要么是任一范围的祖先
should_visit() {
    local rel=$1 scope
    ((${#target_filters[@]} == 0)) && return 0
    for scope in "${target_filters[@]}"; do
        [[ $rel == "$scope" || $rel == "$scope"/* || $scope == "$rel"/* ]] && return 0
    done
    return 1
}

load_prev_cache() {
    prev_lines=()
    build_link_target_map
    [[ -f $dot_cache ]] || return 0
    local line
    while IFS= read -r line; do
        [[ -z $line || $line == \#* ]] && continue
        prev_lines+=("$line")
    done <"$dot_cache"
}

# 一次 find 拿到 $HOME 下所有软链的指向：Windows 上每次 readlink 约 48ms，逐个问几十次就是几秒
build_link_target_map() {
    link_target_map=()
    local p t
    if is_windows; then
        while IFS=$'\t' read -r p t; do
            [[ -n $p ]] && link_target_map[$p]=$t
        done < <(find "$HOME" -path "$backup_root" -prune -o -type l -printf '%p\t%l\n' 2>/dev/null)
        return 0
    fi
    # BSD/macOS 的 find 没有 -printf：非 Windows 环境逐个 readlink（链接数量不多，开销可忽略）
    while IFS= read -r -d '' p; do
        t=$(readlink "$p" 2>/dev/null) || continue
        link_target_map[$p]=$t
    done < <(find "$HOME" -path "$backup_root" -prune -o -type l -print0 2>/dev/null)
}

# 读软链指向：先查批量表，表里没有才 fork readlink
# 结果放全局 _link_target，不用 $(...) 包：命令替换本身就是一次 fork
_link_target=""
link_target_of() {
    local p=$1
    if [[ -n ${link_target_map[$p]+x} ]]; then
        _link_target=${link_target_map[$p]}
        return 0
    fi
    # 不是链接就别 fork：调用方只在缓存/备份里出现过的路径上用它，这里兜底
    [[ -L $p ]] || return 1
    _link_target=$(readlink "$p" 2>/dev/null) || return 1
}

# 缓存里是否出现过该范围（允许 uninstall 清理已经从 configs/ 删掉的路径）
cache_mentions() {
    local scope=$1 line rel
    for line in "${prev_lines[@]}"; do
        parse_entry "$line"
        rel=${_entry_path#"$HOME/"}
        [[ $rel == "$scope" || $rel == "$scope"/* ]] && return 0
    done
    return 1
}

# 校验范围参数，避免拼错范围后“静默成功”
validate_filters() {
    local allow_cached=${1:-} scope
    ((${#target_filters[@]} == 0)) && return 0
    for scope in "${target_filters[@]}"; do
        if [[ $scope == /* || $scope == .. || $scope == ../* || $scope == */../* || $scope == */.. ]]; then
            die "invalid scope (must be a path under configs/): $scope"
        fi
        [[ -e $config_root/$scope || -L $config_root/$scope ]] && continue
        # uninstall 允许清理源已删除的历史链接
        [[ $allow_cached == allow-cached ]] && cache_mentions "$scope" && continue
        die "no such target under configs/: $scope"
    done
}

record() {
    local state=$1 path=$2
    [[ -n ${recorded[$path]+x} ]] && return 0
    if ! printf '%s\t%s\n' "$state" "$path" >>"$cache_out"; then
        die "cannot write dot cache $cache_out"
    fi
    recorded[$path]=$state
}

record_created_dirs() {
    local dir
    for dir in "${created_dirs[@]}"; do
        [[ -d $dir && ! -L $dir ]] || continue
        record dir "$dir"
    done
}

# 目标父路径解析后若落在仓库内，说明它已被某个目录软链覆盖，
# 继续写入会改动仓库源文件（例如目录软链下再按单个文件安装）
parent_resolves_into_repo() {
    local probe=$1 real
    # 用 bash 内建剥尾段，不 fork dirname（Windows 上每次 fork 约 30ms）
    while [[ ! -d $probe ]]; do
        local up=${probe%/*}
        [[ -z $up ]] && up=/
        [[ $up == "$probe" ]] && return 1
        probe=$up
    done
    real=$(cd -P "$probe" && pwd -P) || return 1
    [[ $real == "$config_root" || $real == "$config_root/"* ]]
}

# 从 probe 逐级上溯到 $HOME，只要有一级是软链就返回 0：
# 继续写会把内容写进软链指向的目录（可能在 $HOME 之外），restore 必须先处理
parent_is_symlink() {
    local probe=$1
    while [[ -n $probe && $probe != "$HOME" && $probe == "$HOME"/* ]]; do
        [[ -L $probe ]] && return 0
        probe=${probe%/*}
    done
    return 1
}

# 逐级创建目录，并记住哪些是本次新建的（卸载时只清这些）
# 返回 1 表示被非目录挡住（例如 ~/.local 是个普通文件）：调用方按单条目 skip 处理，而不是整次失败
mkdir_tracked() {
    local dir=$1 missing=() deepest
    while [[ ! -d $dir ]]; do
        missing=("$dir" "${missing[@]}")
        local up=${dir%/*}
        [[ -z $up ]] && up=/
        [[ $up == "$dir" ]] && break
        dir=$up
    done
    ((${#missing[@]} == 0)) && return 0
    # 最浅的那一级已存在但不是目录：再往下 mkdir -p 必然失败，提前告诉调用方
    [[ ( -e ${missing[0]} || -L ${missing[0]} ) && ! -d ${missing[0]} ]] && return 1
    # missing 是“由浅到深”的列表；不立即建，攒起来最后一条 mkdir -p 建完
    local d
    for d in "${missing[@]}"; do
        [[ -n ${created_seen[$d]+x} ]] && continue
        created_seen[$d]=1
        created_dirs+=("$d")
        pending_dirs+=("$d")
    done
}

flush_dirs() {
    ((${#pending_dirs[@]})) || return 0
    if ! mkdir -p "${pending_dirs[@]}"; then
        die "cannot create directory ${pending_dirs[0]}"
        return 1
    fi
    pending_dirs=()
}

# 缓存是“读 -> 改 -> mv”三步，并发跑 install/uninstall 会让一方漏删链接，因此串行化
acquire_lock() {
    local owner="" want="$dot_cache.lock"
    # 只有真正拿到锁才登记全局变量：否则 die 之后 on_exit 会删掉别人持有的锁
    lock_dir=""
    if [[ -d $want ]]; then
        # 锁刚建好、pid 还没写入时另一个进程可能刚好看到空目录：等等再判陈旧，
        # 否则会把正在获取的锁当陈旧锁抢走，两个进程同时写缓存
        local tries=0
        while [[ -z $owner && $tries -lt 5 ]]; do
            [[ -f $want/pid ]] && owner=$(cat "$want/pid" 2>/dev/null || true)
            [[ -n $owner ]] && break
            sleep 0.05 2>/dev/null || true
            tries=$((tries + 1))
        done
        if [[ -n $owner ]] && kill -0 "$owner" 2>/dev/null; then
            die "another dotsave is running (pid $owner, lock: $want)"
        fi
        # 持锁进程已退出（被 SIGKILL 等）：接管，不让用户手动删目录
        printf 'warning: removing stale lock %s (pid %s is gone)\n' "$want" "${owner:-unknown}" >&2
        # 先 mv 再删：两个进程同时判定锁陈旧时，只有一个能 mv 成功，不会删到刚建好的锁
        if mv "$want" "$want.stale.$$" 2>/dev/null; then
            rm -rf "$want.stale.$$"
        fi
    fi
    mkdir "$want" 2>/dev/null || die "cannot create lock $want (another dotsave may have just taken it; retry)"
    lock_dir=$want
    printf '%s\n' "$$" >"$lock_dir/pid"
}

ensure_backup_dir() {
    ((backup_dir_created == 1)) && return 0
    mkdir -p "$backup_dir" || die "cannot create backup dir $backup_dir"
    backup_dir_created=1
}

# restore 写入前处理目标位：
#   返回 1 = 目标已存在且不是软链（调用方按 skip 处理）
#   受管软链直接删；用户自建软链挪进隔离区（不进 backup_root，否则下次 restore 会把隔离区当备份还原）
take_aside() {
    local dst=$1 rel=$2
    [[ -e $dst || -L $dst ]] || return 0
    [[ -L $dst ]] || return 1
    if is_managed_link "$dst"; then
        rm -f "$dst" || die "cannot remove symlink $dst"
        return 0
    fi
    local foreign="$quarantine_dir/$rel" n=1 foreign_parent
    while [[ -e $foreign || -L $foreign ]]; do
        foreign="$quarantine_dir/$rel.$n"
        n=$((n + 1))
    done
    foreign_parent=${foreign%/*}
    mkdir -p "$foreign_parent" || die "cannot create $foreign_parent"
    move_force "$dst" "$foreign" || die "cannot move aside $dst"
    printf 'backup %s -> %s\n' "$dst" "$foreign"
    return 0
}

# 链接单个文件/目录到 $HOME 下对应位置
link_path() {
    local rel=$1 src="$config_root/$1" dst="$HOME/$1" parent tmp backup="" backup_target
    parent=${dst%/*}
    backup_target="$backup_dir/$rel"

    if [[ $dry_run -eq 1 ]]; then
        if [[ -L $dst && $dst -ef $src ]]; then
            printf 'skip   %s (already linked)\n' "$dst"
        elif parent_resolves_into_repo "$parent"; then
            printf 'skip   %s (covered by directory link)\n' "$dst"
        else
            [[ -d $parent ]] || printf 'mkdir  %s\n' "$parent"
            [[ -e $dst || -L $dst ]] && printf 'backup %s -> %s\n' "$dst" "$backup_target"
            printf 'link   %s -> %s\n' "$dst" "$src"
        fi
        return 0
    fi

    # -ef 判同文件：纯内建，零 fork；readlink 一次要 fork 25ms，几十个链接就是 1 秒
    if [[ -L $dst && $dst -ef $src ]]; then
        record link "$dst"
        return 0
    fi

    if parent_resolves_into_repo "$parent"; then
        printf 'skip   %s (covered by directory link)\n' "$dst"
        return 0
    fi

    # 父路径被普通文件挡住时只跳过这一条：整次 install 不该因此失败（否则已建的链接无从清理）
    if ! mkdir_tracked "$parent"; then
        printf 'skip   %s (parent %s is not a directory)\n' "$dst" "$parent" >&2
        skipped_blocked=$((skipped_blocked + 1))
        return 0
    fi

    # 目标不存在（首次安装的常态）：直接建到最终位置。
    # 临时链接 + mv 只是为了保证“替换已有文件”的原子性，而 Windows 上多一次 mv 就是多一次约 50ms 的 fork。
    if [[ ! -e $dst && ! -L $dst ]]; then
        # 攒到同目录的一批再一次建完；换目录或攒够 100 个就先落地
        if [[ -n $pending_parent && $pending_parent != "$parent" ]] || ((${#pending_dst[@]} >= 100)); then
            flush_links
        fi
        pending_parent=$parent
        pending_dst+=("$dst")
        pending_src+=("$src")
        return 0
    fi

    # 目标已存在：先建临时链接，再把旧文件移到备份、把临时链接原子换上去
    # 这条路要用真实目录（mv/备份需要），先把攒下的目录落地
    flush_dirs
    tmp="$parent/.dotsave.tmp.$$.$RANDOM"
    current_tmp=$tmp
    if ! link_force "$src" "$tmp"; then
        rm -f "$tmp" && current_tmp=""
        die "failed to create symlink $tmp -> $src"
    fi
    if [[ ! -L $tmp || ! $tmp -ef $src ]]; then
        rm -f "$tmp" && current_tmp=""
        die "symlink was not created as a real link (enable Windows Developer Mode?): $tmp"
    fi
    # 原有配置移动到本次备份目录下保留，绝不 rm -rf 用户数据
    if [[ -e $dst || -L $dst ]]; then
        ensure_backup_dir
        backup=$backup_target
        # 同一路径重复 install 时不要覆盖上一次的备份
        if [[ -e $backup || -L $backup ]]; then
            local n=1
            while [[ -e "$backup.$n" || -L "$backup.$n" ]]; do n=$((n + 1)); done
            backup="$backup.$n"
        fi
        local backup_parent=${backup%/*}
        mkdir -p "$backup_parent" || die "cannot create $backup_parent"
        if ! move_force "$dst" "$backup"; then
            rm -f "$tmp" && current_tmp=""
            die "failed to move aside $dst"
        fi
        printf 'backup %s -> %s\n' "$dst" "$backup"
    fi
    if ! move_force "$tmp" "$dst"; then
        # 换回原配置，避免链接失败后配置丢失
        [[ -n $backup ]] && move_force "$backup" "$dst"
        rm -f "$tmp" && current_tmp=""
        die "failed to install symlink $dst -> $src"
    fi
    current_tmp=""
    new_links=$((new_links + 1))
    link_target_map[$dst]=$src # 批量表里还是旧指向，同步一次
    record link "$dst"
    printf 'linked %s -> %s\n' "$dst" "$src"
}

# 取 rel 在 dict 中的最长前缀命中：先精确匹配，再逐级回退到父路径，O(路径深度)
_dict_key=""
_dict_cmd=""
dict_key_of() {
    local probe=$1
    _dict_key=""
    _dict_cmd=""
    while [[ -n $probe ]]; do
        if [[ -n ${dict[$probe]+x} ]]; then
            _dict_key=$probe
            _dict_cmd=${dict[$probe]}
            return 0
        fi
        [[ $probe == */* ]] || break
        probe=${probe%/*}
    done
    return 1
}

is_recurse_dir() {
    local rel=$1 dir
    # Windows 上 .local 不走递归（见 win_skip_roots）
    not_applicable "$rel" && return 1
    for dir in "${recurse_dirs[@]}"; do
        [[ $rel == "$dir" ]] && return 0
    done
    return 1
}

# 命中映射则处理它（缺命令时登记为 skip）；未命中返回 1。永远返回 0/1，不泄漏 link_path 的退出码
link_if_matched() {
    local rel=$1
    # Windows 上不适用（例如 .local）：和未登记的文件一样静默跳过，不留记录也不报 missing
    not_applicable "$rel" && return 0
    dict_key_of "$rel" || return 1
    if ! have_cmd "$_dict_cmd"; then
        if [[ $dry_run -eq 1 ]]; then
            printf 'skip   %s (missing %s)\n' "$rel" "$_dict_cmd" >&2
        else
            # 走 stderr：install 的 stdout 只留“真的做了事”的行，便于脚本解析
            printf 'skip   %s (missing %s)\n' "$rel" "$_dict_cmd" >&2
            record skip "$HOME/$rel"
            skipped=$((skipped + 1))
        fi
        return 0
    fi
    link_path "$rel"
    return 0
}

# 三态决策：link（整项链接）/ recurse（进目录继续）/ skip（忽略）
_decide() {
    local rel=$1 path="$config_root/$1"
    _decision=skip
    _skip_reason=""
    # Windows 上不适用（例如 .local）：静默跳过
    not_applicable "$rel" && return 0
    if [[ -d $path && ! -L $path ]]; then
        # 精确命中映射且不属于“只递归”的目录 -> 整体链接，不再向下递归
        if in_scope "$rel" && dict_key_of "$rel" && [[ $_dict_key == "$rel" ]] && ! is_recurse_dir "$rel"; then
            _decision=link
        else
            _decision=recurse
        fi
        return 0
    fi
    [[ -L $path ]] && {
        _decision=skip
        _skip_reason="symlink inside configs/ is not supported"
        return 0
    }
    [[ -f $path ]] || return 0
    in_scope "$rel" || return 0
    dict_key_of "$rel" || return 0
    _decision=link
    return 0
}

get_dir() {
    local dir=$1 path rel
    for path in "$dir"/*; do
        rel=${path#"$config_root/"}
        should_visit "$rel" || continue
        _decide "$rel"
        case $_decision in
        link) link_if_matched "$rel" || true ;;
        recurse) get_dir "$path" ;;
        skip) [[ -n $_skip_reason ]] && printf 'skip   %s (%s)\n' "$path" "$_skip_reason" >&2 ;;
        esac
    done
    return 0 # 循环体的返回值绝不能成为本函数的退出码
}

# 缓存首行记录安装时的 configs/ 根；旧格式没有该行时用第一条记录的链接目标反推
cache_root_of() {
    local line rel target root="" first_entry=""
    while IFS= read -r line; do
        case $line in
            '# root='*)
                root=${line#'# root='}
                break
                ;;
            '' | '#'*)
                continue
                ;;
            *)
                first_entry=$line
                break
                ;;
        esac
    done <"$dot_cache"
    if [[ -n $root ]]; then
        printf '%s\n' "${root%/}"
        return 0
    fi
    parse_entry "$first_entry"
    first_entry=$_entry_path
    if [[ -n $first_entry && -L $first_entry ]]; then
        if link_target_of "$first_entry"; then target=$_link_target; else target=""; fi
        rel=${first_entry#"$HOME/"}
        if [[ -n $target && $target == */"$rel" ]]; then
            printf '%s\n' "${target%/"$rel"}"
            return 0
        fi
    fi
    printf '%s\n' "$config_root"
}

is_managed_link() {
    local path=$1 rel=${1#"$HOME/"} target cache_root=${2:-}
    [[ -L $path ]] || return 1
    link_target_of "$path" || return 1
    target=$_link_target
    [[ $target == "$config_root/$rel" ]] && return 0
    [[ -n $cache_root && $target == "$cache_root/"* ]] && return 0
    return 1
}

# 把旧缓存里仍然有效的条目搬进新缓存：全量/范围安装、以及中途失败都不会丢记录
# 某个祖先目录本次会被整体链接：它子树下的旧记录（子文件 link、子目录 dir）都已失效，
# 留在缓存里就成了“记录有、软链没有”的幽灵条目
ancestor_is_link() {
    local rel=${1#"$HOME/"} up
    while [[ $rel == */* ]]; do
        up=${rel%/*}
        [[ -z $up ]] && return 1
        rel=$up
        [[ -e $config_root/$rel || -L $config_root/$rel ]] || return 1
        _decide "$rel"
        [[ $_decision == link ]] && return 0
    done
    return 1
}

carry_over_prev() {
    local line
    carry_lines=()
    carry_seen=()
    for line in "${prev_lines[@]}"; do
        parse_entry "$line"
        [[ -n ${carry_seen[$_entry_path]+x} ]] && continue
        ancestor_is_link "$_entry_path" && continue
        case $_entry_state in
        dir)
            # 这个目录本次会被整目录链接覆盖时，不能把旧 dir 记录带进来：
            # record() 按路径去重，旧的 dir 会抢走本次 link_path 写出的 link 记录
            local rel=${_entry_path#"$HOME/"}
            if [[ $rel != "$_entry_path" && ( -e $config_root/$rel || -L $config_root/$rel ) ]]; then
                _decide "$rel"
                [[ $_decision == link ]] && continue
            fi
            [[ -d $_entry_path && ! -L $_entry_path ]] || continue
            ;;
        skip)
            # 仍缺命令时保留；否则由本次遍历重新决定
            local rel=${_entry_path#"$HOME/"}
            [[ -e $config_root/$rel || -L $config_root/$rel ]] || continue
            dict_key_of "$rel" || continue
            have_cmd "$_dict_cmd" && continue
            ;;
        *)
            is_managed_link "$_entry_path" || continue
            ;;
        esac
        # 先只登记不写盘：restore 会把路径换成普通文件，必须等走完后再按实际状态复核
        carry_lines+=("$_entry_state"$'\t'"$_entry_path")
        carry_seen[$_entry_path]=$_entry_state
    done
}

# 把旧条目真正写回缓存。restore 之后调用，所以每条都要按当前实际状态重新复核：
# 旧 link 已被 restore 换成普通文件时必须丢弃，否则缓存里留下“记录有、软链没有”的幽灵条目。
# restore_walk / link_path 本次已经写过的路径以它们为准。
flush_carry() {
    local line state path rel
    for line in "${carry_lines[@]}"; do
        state=${line%%$'\t'*}
        path=${line#*$'\t'}
        [[ -n ${recorded[$path]+x} ]] && continue
        case $state in
        dir) [[ -d $path && ! -L $path ]] || continue ;;
        skip)
            rel=${path#"$HOME/"}
            [[ -e $config_root/$rel || -L $config_root/$rel ]] || continue
            dict_key_of "$rel" || continue
            have_cmd "$_dict_cmd" && continue
            ;;
        *) is_managed_link "$path" || continue ;;
        esac
        printf '%s\t%s\n' "$state" "$path" >>"$cache_out" || die "cannot write dot cache $cache_out"
        recorded[$path]=$state
    done
    carry_lines=()
    carry_seen=()
}

# 旧缓存属于另一个仓库根：如果那个根已经不存在、且它建的链接全都悬空了，
# 就认为可以接管。否则 install 会让用户去跑一个会删掉另一份仓库链接的 uninstall。
cache_is_orphaned() {
    local old_root=$1 line target
    [[ -n $old_root ]] || return 1
    [[ -d $old_root ]] && return 1
    for line in "${prev_lines[@]}"; do
        parse_entry "$line"
        [[ $_entry_state == link ]] || continue
        link_target_of "$_entry_path" || continue
        target=$_link_target
        # 不是老根建的链接：不归它管，忽略
        [[ $target == "$old_root/"* ]] || continue
        # 链接还在但目标文件已经没了（悬空）：说明那个仓库确实不在了
        [[ -e $_entry_path ]] && return 1
    done
    return 0
}

install_mode() {
    local existing_root
    validate_filters
    local cache_parent=${dot_cache%/*}
    mkdir -p "$cache_parent" || die "cannot create $cache_parent"
    # 先加锁再读缓存：读快照与写回之间必须没有别人插进来，否则会用旧快照覆盖别人的结果
    acquire_lock
    load_prev_cache
    if [[ -f $dot_cache ]]; then
        existing_root=$(cache_root_of)
        if [[ $existing_root != "$config_root" ]]; then
            if cache_is_orphaned "$existing_root"; then
                printf 'note: adopting dot cache from %s (that repository root is gone)\n' "$existing_root" >&2
            else
                die "dot cache belongs to another repository root: $existing_root (current: $config_root); run uninstall first"
            fi
        fi
    fi
    installing=1
    # 边装边写临时缓存：中途失败也能留下已建链接的记录
    cache_tmp=$(mktemp "$dot_cache.XXXXXX") || die "cannot create temp cache"
    cache_out=$cache_tmp
    printf '# root=%s\n' "$config_root" >"$cache_out" || die "cannot write $cache_out"
    carry_over_prev
    flush_carry
    get_dir "$config_root"
    flush_dirs
    flush_links
    record_created_dirs
    move_force "$cache_tmp" "$dot_cache" || die "cannot update dot cache $dot_cache"
    cache_tmp=""
    installing=0
    cache_out="$dot_cache"
    ((backup_dir_created == 1)) && printf 'backup dir: %s\n' "$backup_dir"
    printf 'done: %d new link(s), %d entr%s in %s' \
        "$new_links" "${#recorded[@]}" "$([[ ${#recorded[@]} == 1 ]] && echo y || echo ies)" "$dot_cache"
    # 只统计本次运行跳过的项（缓存里的旧 skip 记录会重装，重复计数会让人以为每次都失败）
    ((skipped > 0)) && printf ' (%d skipped: missing command)' "$skipped"
    ((skipped_blocked > 0)) && printf ' (%d skipped: parent is not a directory)' "$skipped_blocked"
    printf '\n'
}

dry_run_mode() {
    validate_filters
    dry_run=1
    build_link_target_map
    get_dir "$config_root"
    printf 'dry-run: nothing was changed (backup dir would be %s)\n' "$backup_dir"
}

uninstall_mode() {
    local line rel path state target cache_root removed=0 kept=0
    local -a out=() dirs=() rm_paths=()
    if [[ ! -f $dot_cache ]]; then
        printf 'no dot cache: %s\n' "$dot_cache" >&2
        return 0
    fi
    acquire_lock
    # 加锁之后再读缓存：先把缓存整体读进内存，绝不能边读边改同一个文件（会截断后漏删剩余条目）；
    # 也不能在加锁前读快照，否则旧快照会把别人刚写入的记录覆盖掉
    load_prev_cache
    validate_filters allow-cached

    cache_root=$(cache_root_of)
    cache_tmp=$(mktemp "$dot_cache.XXXXXX") || die "cannot create temp cache"
    cache_out=$cache_tmp
    # 保留缓存里的旧根：范围卸载可能留下范围外的旧根链接，后续卸载还要靠它识别；
    # 旧根已不存在时，下一次 install 会通过 cache_is_orphaned 接管
    printf '# root=%s\n' "$cache_root" >"$cache_out" || die "cannot write $cache_out"

    for line in "${prev_lines[@]}"; do
        parse_entry "$line"
        state=$_entry_state
        path=$_entry_path
        rel=${path#"$HOME/"}
        if ! in_scope "$rel"; then
            case $state in
            dir)
                [[ -d $path && ! -L $path ]] || continue
                # 范围外的目录记录也尝试清理：别的范围卸载后它可能已经空了
                dirs+=("$path")
                continue
                ;;
            skip) ;;
            *) is_managed_link "$path" "$cache_root" || continue ;;
            esac
            out+=("$state"$'\t'"$path")
            continue
        fi
        case $state in
        dir)
            # 只清理安装时新建、且当前为空的目录；非空则保留记录
            dirs+=("$path")
            ;;
        skip)
            # 本来就是没装上的登记，范围卸载时直接丢弃
            ;;
        *)
            # 已经不是符号链接了（用户删掉或换成真文件）：直接丢弃记录，不碰用户数据
            if [[ ! -L $path ]]; then
                continue
            fi
            if link_target_of "$path"; then target=$_link_target; else target=""; fi
            if [[ $target == "$cache_root/"* || $target == "$config_root/"* ]]; then
                rm_paths+=("$path")
                unset 'link_target_map[$path]'
                printf 'rm     %s\n' "$path"
                removed=$((removed + 1))
            else
                printf 'skip   %s (not managed: %s)\n' "$path" "$target" >&2
            fi
            ;;
        esac
    done

    # 一次 rm 删完：Windows 上每个外部命令约 25~50ms，55 个链接逐个删要 1.3 秒
    if ((${#rm_paths[@]})); then
        rm -f -- "${rm_paths[@]}" || true
        for path in "${rm_paths[@]}"; do
            [[ ! -e $path && ! -L $path ]] || die "cannot remove $path"
        done
    fi

    # 目录按深度倒序清理（先深后浅），rmdir 失败（非空）就把记录留下
    if ((${#dirs[@]})); then
        local -a sorted_dirs=() failed_dirs=()
        while IFS= read -r path; do
            [[ -n $path ]] || continue
            sorted_dirs+=("$path")
        done < <(printf '%s\n' "${dirs[@]}" | sort -r)
        # 同样批量：非空的 rmdir 失败但不影响其它，后面用 -d 逐条核实（纯内建，不 fork）
        rmdir "${sorted_dirs[@]}" 2>/dev/null || true
        for path in "${sorted_dirs[@]}"; do
            if [[ -d $path && ! -L $path ]]; then
                failed_dirs+=("$path")
            else
                printf 'rmdir  %s\n' "$path"
            fi
        done
        for path in "${failed_dirs[@]}"; do
            out+=("dir"$'\t'"$path")
        done
    fi

    for line in "${out[@]}"; do
        if ! printf '%s\n' "$line" >>"$cache_out"; then
            die "cannot write $cache_out"
        fi
        kept=$((kept + 1))
    done

    if ((kept > 0)); then
        move_force "$cache_tmp" "$dot_cache" || die "cannot update dot cache $dot_cache"
    else
        rm -f "$cache_tmp" "$dot_cache"
    fi
    cache_tmp=""
    cache_out="$dot_cache"
    printf 'removed %d link(s)\n' "$removed"
}

# 把某次备份目录里的内容放回原位（复制，备份本身保留）
restore_mode() {
    local src=${1:-}
    [[ -n $src ]] || {
        printf 'usage: %s restore <备份目录（%s 下的某一次）> [范围...]\n' "$0" "$backup_root" >&2
        if [[ -d $backup_root ]]; then
            printf 'available backups in %s:\n' "$backup_root" >&2
            local d
            for d in "$backup_root"/*; do [[ -d $d ]] && printf '  %s\n' "$d" >&2; done
        fi
        return 1
    }
    [[ -d $src ]] || die "no such backup directory: $src"
    local real_src real_root
    real_src=$(cd -P "$src" && pwd -P) || die "cannot resolve $src"
    # 没有任何备份时不能放过越界检查：否则 restore /任意目录 会把内容倒进 $HOME
    [[ -d $backup_root ]] || die "no backups yet: $backup_root (run install first)"
    real_root=$(cd -P "$backup_root" && pwd -P)
    [[ $real_src == "$real_root" || $real_src == "$real_root/"* ]] ||
        die "restore source must be under $backup_root: $real_src"
    # 只接受 backup_root 的直接子目录：传根目录或更深的子目录会把时间戳/子路径当成目标路径写进 $HOME
    [[ ${real_src%/*} == "$real_root" ]] ||
        die "restore source must be one specific backup dir under $backup_root: $real_src"

    target_filters=()
    local arg
    for arg in "${@:2}"; do
        while [[ $arg == ./* ]]; do arg=${arg#./}; done
        arg=${arg#configs/}
        while [[ $arg == ./* ]]; do arg=${arg#./}; done
        while [[ $arg == */ ]]; do arg=${arg%/}; done
        [[ -z $arg ]] && continue
        if [[ $arg == . || $arg == configs ]]; then
            printf 'note: "%s" means all of configs/\n' "$arg" >&2
            continue
        fi
        target_filters+=("$arg")
    done
    # 不能用 validate_filters：它要求目标还在 configs/ 里，而“源已删掉、只想拿回备份”正是 restore 的场景
    if ((${#target_filters[@]})); then
        for arg in "${target_filters[@]}"; do
            if [[ $arg == /* || $arg == .. || $arg == ../* || $arg == */../* || $arg == */.. ]]; then
                die "invalid scope (must be a path under configs/): $arg"
            fi
            # 范围必须真的在备份里：只在 configs/ 里存在的话什么也恢复不了，静默成功会误导
            [[ -e $real_src/$arg || -L $real_src/$arg ]] ||
                die "no such target in backup: $arg (configs/ is not consulted here)"
        done
    fi

    # restore 同样会改动链接与目录，必须维护缓存：否则把链接换成普通文件后会留下
    # “记录有、软链没有”的幽灵条目，重建的软链则变成 uninstall 删不掉的孤儿
    local cache_parent=${dot_cache%/*}
    mkdir -p "$cache_parent" || die "cannot create $cache_parent"
    acquire_lock
    load_prev_cache
    begin_restore_cache

    restore_src=$real_src
    restored=0
    restore_skipped=0
    restore_walk "$real_src"
    finish_restore_cache
    if ((restored == 0 && restore_skipped > 0)); then
        printf 'nothing restored: %d target(s) skipped (see messages above; uninstall first to replace existing files)\n' \
            "$restore_skipped" >&2
    fi
    printf 'restored %d entr%s\n' "$restored" "$([[ $restored == 1 ]] && echo y || echo ies)"
    printf 'note: run "%s install" afterwards to re-link the configs\n' "${0##*/}"
}

restore_walk() {
    local dir=$1 path rel dst
    for path in "$dir"/*; do
        rel=${path#"$restore_src/"}
        dst="$HOME/$rel"
        # 老版本把用户软链放在 <备份>/.restore/，它不是备份内容，不能当成 ~/.restore 还原
        [[ $rel == .restore || $rel == .restore/* ]] && continue
        if [[ -d $path && ! -L $path ]]; then
            # 目录用 should_visit：范围 .config/niri 时必须先进 .config 才能下钻
            should_visit "$rel" || continue
            # 与文件分支同样先判断再写：目录软链指向仓库时，mkdir 会把目录建进工作区
            if parent_resolves_into_repo "$dst"; then
                printf 'skip   %s (parent is a symlink into the repo; run "%s" uninstall first)\n' "$dst" "${0##*/}" >&2
                restore_skipped=$((restore_skipped + 1))
                continue
            fi
            if [[ -L $dst ]] && ! take_aside "$dst" "$rel"; then
                printf 'skip   %s (exists and is not a symlink)\n' "$dst" >&2
                restore_skipped=$((restore_skipped + 1))
                continue
            fi
            if [[ ! -d $dst ]]; then
                # 父级被普通文件占住时只跳过这一棵子树，不能让 set -e 把整次 restore 打断
                if ! mkdir_tracked "$dst"; then
                    printf 'skip   %s (parent %s is not a directory)\n' "$dst" "${dst%/*}" >&2
                    restore_skipped=$((restore_skipped + 1))
                    continue
                fi
                flush_dirs
            fi
            restore_walk "$path"
            continue
        fi
        in_scope "$rel" || continue
        [[ -e $path || -L $path ]] || continue
        local dst_parent=${dst%/*}
        # 先判断再写：父路径是软链时，mkdir/cp 都会落到它指向的地方（可能在 $HOME 之外）
        if parent_resolves_into_repo "$dst_parent"; then
            printf 'skip   %s (parent is a symlink into the repo; run "%s" uninstall first)\n' "$dst" "${0##*/}" >&2
            restore_skipped=$((restore_skipped + 1))
            continue
        fi
        if parent_is_symlink "$dst_parent"; then
            printf 'skip   %s (parent %s is a symlink; run "%s" uninstall first)\n' "$dst" "$dst_parent" "${0##*/}" >&2
            restore_skipped=$((restore_skipped + 1))
            continue
        fi
        if [[ ! -d $dst_parent ]] && ! mkdir_tracked "$dst_parent"; then
            printf 'skip   %s (parent %s is not a directory)\n' "$dst" "$dst_parent" >&2
            restore_skipped=$((restore_skipped + 1))
            continue
        fi
        flush_dirs
        if ! take_aside "$dst" "$rel"; then
            printf 'skip   %s (exists and is not a symlink)\n' "$dst" >&2
            restore_skipped=$((restore_skipped + 1))
            continue
        fi
        if [[ -L $path ]]; then
            # 备份里的软链不能靠 cp -a：Git Bash 下会直接失败（cannot create symbolic link）
            local link_target
            link_target_of "$path" || die "cannot read symlink $path"
            link_target=$_link_target
            link_force "$link_target" "$dst" || die "failed to restore symlink $dst"
            link_target_map[$dst]=$link_target
        elif ! cp -a "$path" "$dst"; then
            die "failed to restore $dst"
        fi
        # 只有仍指向 configs/ 的软链才是受管链接；普通文件/用户软链不该进缓存
        if [[ -L $dst ]] && is_managed_link "$dst"; then
            record link "$dst"
        fi
        printf 'restore %s\n' "$dst"
        restored=$((restored + 1))
    done
    return 0
}

# restore 的缓存按 install 的规矩重写：旧条目按当前状态筛选，再补上本次新建的目录。
# 缓存先建好再边走边写，中途失败时 on_exit 会把已恢复的链接记录下来，不留孤儿。
begin_restore_cache() {
    local old_root cache_root=$config_root
    if [[ -f $dot_cache ]]; then
        old_root=$(cache_root_of)
        # 仓库搬家后老根已不存在：沿旧根，别把别人仓库的链接认成自己的
        [[ -n $old_root ]] && cache_root=$old_root
    fi
    created_dirs=()
    created_seen=()
    restoring=1
    cache_tmp=$(mktemp "$dot_cache.XXXXXX") || die "cannot create temp cache"
    cache_out=$cache_tmp
    recorded=()
    printf '# root=%s\n' "$cache_root" >"$cache_out" || die "cannot write $cache_out"
    carry_over_prev
}

finish_restore_cache() {
    # restore_walk 已经改变了路径的实际状态，现在才能把旧条目按当前状态写回去
    flush_carry
    record_created_dirs
    move_force "$cache_tmp" "$dot_cache" || die "cannot update dot cache $dot_cache"
    cache_tmp=""
    restoring=0
    cache_out="$dot_cache"
}

# 只保留最近 N 次备份（默认 1），其余整目录删除。备份是本次工具自己建的，删它不涉及用户数据
prune_mode() {
    local keep=${1:-1} entry name
    local -a dirs=() keep_dirs=() drop_dirs=()
    if [[ ! $keep =~ ^[0-9]+$ ]] || ((keep < 1)); then
        die "prune expects a positive number, got: ${keep:-<empty>}"
    fi
    [[ -d $backup_root ]] || {
        printf 'no backups yet: %s\n' "$backup_root"
        return 0
    }
    # 与 install/uninstall/restore 串行化，避免 restore 正在读取的旧备份被并发 prune 删掉
    acquire_lock
    for entry in "$backup_root"/*; do
        [[ -d $entry ]] || continue
        name=$(basename "$entry")
        # 只认本工具自己的目录名 <YYYYmmdd-HHMMSS>-<pid>；手写的/manual 之类的名字一律不动
        [[ $name =~ ^[0-9]{8}-[0-9]{6}-[0-9]+$ ]] || continue
        dirs+=("$name")
    done
    if ((${#dirs[@]} == 0)); then
        printf 'no backups yet: %s\n' "$backup_root"
        return 0
    fi
    # 目录名是 <YYYYmmdd-HHMMSS>-<pid>，按名字排序等价于按时间排序（同一秒内多次运行靠 pid 区分）
    # pid 必须按数字比较：按字典序 "1000" < "999"，会把同秒内更晚的备份误判成更早的
    while IFS= read -r name; do
        keep_dirs+=("$name")
    done < <(printf '%s\n' "${dirs[@]}" | sort -t- -k1,1r -k2,2nr -k3,3nr | head -n "$keep")
    for name in "${dirs[@]}"; do
        local seen=0 kept
        for kept in "${keep_dirs[@]}"; do
            [[ $kept == "$name" ]] && seen=1 && break
        done
        ((seen == 1)) || drop_dirs+=("$name")
    done
    if ((${#drop_dirs[@]} == 0)); then
        printf 'kept %d backup(s), nothing to prune\n' "${#keep_dirs[@]}"
        return 0
    fi
    for name in "${drop_dirs[@]}"; do
        rm -rf "$backup_root/$name" || die "cannot remove $backup_root/$name"
        printf 'prune  %s\n' "$backup_root/$name"
    done
    printf 'kept %d backup(s), removed %d\n' "${#keep_dirs[@]}" "${#drop_dirs[@]}"
}

case "${1:-}" in
install)
    install_mode
    ;;
dry-run)
    dry_run_mode
    ;;
uninstall)
    uninstall_mode
    ;;
restore)
    restore_mode "${@:2}"
    ;;
prune)
    prune_mode "${2:-1}"
    ;;
*)
    echo "usage: $0 <install|uninstall|dry-run|restore|prune> [范围...]（例如 .pi 或 .config/niri）" >&2
    echo "      HOME=$HOME" >&2
    exit 1
    ;;
esac
