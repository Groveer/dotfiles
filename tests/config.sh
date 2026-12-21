#!/usr/bin/env bash
# config.sh 回归测试：在隔离的临时 HOME 里跑，不触碰真实 $HOME
# 用法: bash tests/config.sh   （Linux / macOS / Windows Git Bash 均可）
set -uo pipefail

repo_root=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
sb=$(mktemp -d "${TMPDIR:-/tmp}/dotsave-test.XXXXXX")
trap 'rm -rf "$sb"' EXIT

home="$sb/home"
mkdir -p "$home" "$sb/bin" "$sb/repo"
cp -r "$repo_root/configs" "$sb/repo/configs"
cp "$repo_root/config.sh" "$sb/repo/config.sh"
chmod +x "$sb/repo/config.sh"

# 假命令：让所有 dict 条目都能命中。绝不伪造 bash，否则会遮蔽真 bash
for c in niri wayfire mangohud swaylock dunst waybar rofi nwg-look swayidle \
    nvim alacritty mpv kitty ghostty fastfetch zsh ssh git fish starship gdb \
    pip pi uv npm rustup google-chrome-stable chromium codium \
    microsoft-edge-stable sccache nix quickshell; do
    printf '#!/bin/sh\n' >"$sb/bin/$c"
    chmod +x "$sb/bin/$c"
done

export HOME="$home"
export DOTSAVE_HOME="$home" # config.sh 优先用 DOTSAVE_HOME，隔离测试靠它
# 守卫：config.sh 会优先读 DOTSAVE_HOME，一旦它没传下去就会直接改真实 $HOME
# （2026-12-19 曾因 HOME= 覆盖无效，把真实 ~/.gitconfig 挪进了沙箱备份目录）
[[ $DOTSAVE_HOME == "$sb"/* ]] || {
    printf 'FATAL: DOTSAVE_HOME escaped the sandbox: %s\n' "$DOTSAVE_HOME" >&2
    exit 1
}
export PATH="$sb/bin:$PATH"
cache="$home/.cache/dotsave"
cfg="$sb/repo/config.sh"

pass=0
fail=0
ok() { # ok <名称> <实际> <期望>
    if [[ $2 == "$3" ]]; then
        pass=$((pass + 1))
        printf '  ok   %s\n' "$1"
    else
        fail=$((fail + 1))
        printf '  FAIL %s\n    期望: %s\n    实际: %s\n' "$1" "$3" "$2"
    fi
}
run() { bash "$cfg" "$@" 2>&1; }
links() { # 受管链接数：备份目录里的历史副本不算（restore 会把用户的软链挪进备份）
    find "$home" -path "$home/.cache/dotsave-backup" -prune -o -type l -print | wc -l | tr -d ' '
}
entries() { # 缓存里非注释行数（grep -vc 无匹配时退出码非零，不能写成 || echo 0，否则输出 0\n0）
    local n=0
    [[ -f $cache ]] && n=$(grep -vc '^#' "$cache") || n=0
    printf '%s' "$n"
}

echo '== 没有任何备份时 restore 拒绝任意目录 =='
fresh="$sb/home2"
mkdir -p "$fresh" "$sb/victim/sub"
echo secret >"$sb/victim/secret.txt"
echo more >"$sb/victim/sub/x.txt"
ok '没有备份目录时拒绝 restore' \
    "$(DOTSAVE_HOME="$fresh" bash "$cfg" restore "$sb/victim" 2>&1 | head -1; DOTSAVE_HOME="$fresh" bash "$cfg" restore "$sb/victim" >/dev/null 2>&1; echo "rc=$?")" \
    "error: no backups yet: $fresh/.cache/dotsave-backup (run install first)
rc=1"
ok '被拒时不往 HOME 写文件' "$(find "$fresh" -type f | wc -l | tr -d ' ')" '0'

echo '== install 基本行为 =='
run install >/dev/null
ok '缓存首行记录 configs 根' "$(head -1 "$cache")" "# root=$sb/repo/configs"
ok '幂等：第二次不新建链接' "$(run install | tail -1)" \
    "done: 0 new link(s), $(entries) entries in $cache"
ok 'dry-run 不写缓存' "$(rm -f "$cache"; run dry-run >/dev/null; [[ -f $cache ]] && echo 写了 || echo 未写)" '未写'

echo '== 未登记在 dict 里的文件不会中断安装 =='
before=$(links)
echo x >"$sb/repo/configs/.bashrc"
run install >/dev/null
ok '退出码' "$?" '0'
ok '链接数量不变' "$(links)" "$before"
rm -f "$sb/repo/configs/.bashrc"

echo '== 安装中途失败：已建链接必须留下记录 =='
: >"$home/.cache/dotsave-backup"
run install >/dev/null
ok '失败后缓存仍完整' "$(entries)" "$before"
rm -f "$home/.cache/dotsave-backup"
run uninstall >/dev/null
ok '回滚后无残留链接' "$(links)" '0'

echo '== uninstall 校验范围（不再静默成功）=='
run install >/dev/null
ok 'uninstall .nosuch' "$(run uninstall .nosuch >/dev/null; echo $?)" '1'
ok 'uninstall ../configs/.pi' "$(run uninstall ../configs/.pi >/dev/null; echo $?)" '1'
ok 'install .nosuch' "$(run install .nosuch >/dev/null; echo $?)" '1'
ok '"." 显式提示全量语义' "$(run install . | head -1)" 'note: "." means all of configs/'
run uninstall >/dev/null

echo '== 范围参数归一化（./ 与 configs/ 前缀重复/混合）=='
norm_home="$sb/home-norm"
mkdir -p "$norm_home"
DOTSAVE_HOME="$norm_home" bash "$cfg" install 'configs/./.pi' >/dev/null 2>&1
ok 'configs/./.pi 能正确安装 .pi' \
    "$([[ -L $norm_home/.pi/web-search.json ]] && echo 软链 || echo 未建)" '软链'
DOTSAVE_HOME="$norm_home" bash "$cfg" uninstall '././.pi' >/dev/null 2>&1
ok '././.pi 能正确卸载' \
    "$([[ ! -L $norm_home/.pi/web-search.json ]] && echo 已删 || echo 残留)" '已删'

echo '== 不删除用户自建目录 =='
mkdir -p "$home/.local/bin"
run install .local >/dev/null
run uninstall .local >/dev/null
ok '~/.local/bin 仍在' "$([[ -d $home/.local/bin ]] && echo 在 || echo 没了)" '在'
rm -rf "$home/.local"

ok '范围 uninstall 清理 install 新建的空目录' \
    "$(run install .local >/dev/null; run uninstall .local/bin >/dev/null; [[ -d $home/.local/bin ]] && echo 残留 || echo 已清理)" \
    '已清理'

echo '== POSIX 上 .local 按文件链接（不整目录替换用户目录）=='
# 用只把 uname 报成 Linux 的壳子跑：Windows 上 .local 整棵被跳过，测不到这条分支
uname_posix="$sb/uname-posix"
mkdir -p "$uname_posix"
printf '#!/bin/sh\necho Linux\n' >"$uname_posix/uname"
chmod +x "$uname_posix/uname"
posix_run() { MSYS=winsymlinks:nativestrict PATH="$uname_posix:$PATH" bash "$cfg" "$@" 2>&1; }
mkdir -p "$home/.local/bin"
printf 'mine\n' >"$home/.local/bin/mytool"
posix_run install .local >/dev/null
ok 'POSIX: .local/bin 保持为真实目录' \
    "$([[ -d $home/.local/bin && ! -L $home/.local/bin ]] && echo 目录 || echo 其他)" '目录'
ok 'POSIX: 用户文件未被挪进备份' "$(cat "$home/.local/bin/mytool" 2>/dev/null)" 'mine'
ok 'POSIX: 子文件逐个链接' \
    "$([[ -L $home/.local/bin/startde ]] && echo 软链 || echo 非软链)" '软链'
posix_run uninstall .local >/dev/null
ok 'POSIX: uninstall 后用户目录仍在' \
    "$([[ -d $home/.local/bin && ! -L $home/.local/bin ]] && echo 在 || echo 没了)" '在'
rm -rf "$home/.local"

echo '== dir 记录对应的目录被换成软链：uninstall 不保留幽灵记录 =='
ghost="$sb/home-ghost"
mkdir -p "$ghost/.config" "$sb/ghost-target"
DOTSAVE_HOME="$ghost" bash "$cfg" install .config/niri/config.kdl >/dev/null 2>&1
rm -rf "$ghost/.config/niri"
MSYS=winsymlinks:nativestrict ln -s "$sb/ghost-target" "$ghost/.config/niri" 2>/dev/null ||
    ln -s "$sb/ghost-target" "$ghost/.config/niri"
DOTSAVE_HOME="$ghost" bash "$cfg" uninstall >/dev/null 2>&1
ok 'dir 被换成软链后 uninstall 不保留幽灵记录' \
    "$([[ -f $ghost/.cache/dotsave ]] && echo 残留 || echo 已清理)" '已清理'
ok '用户自建软链保留' "$([[ -L $ghost/.config/niri ]] && echo 保留 || echo 没了)" '保留'

echo '== Windows 上不碰 .local（软链在 ~/.local/bin 里执行不了）=='
# 用一个只把 uname 报成 MSYS_NT 的壳子跑 config.sh：Git Bash 下 ln -s 会退化成副本，这里顺便绕开
uname_stub="$sb/uname-stub"
mkdir -p "$uname_stub"
printf '#!/bin/sh\necho MSYS_NT-10.0-19045\n' >"$uname_stub/uname"
chmod +x "$uname_stub/uname"
win_run() { PATH="$uname_stub:$PATH" bash "$cfg" "$@" 2>&1; }
mkdir -p "$home/.local/share/keep" "$home/.local/bin"
printf 'user-data\n' >"$home/.local/share/keep/file.conf"
before_win=$(links)
win_run install .local >/dev/null
ok 'Windows: install .local 不建任何链接' "$(links)" "$before_win"
ok 'Windows: 不碰用户 ~/.local 内容' "$(cat "$home/.local/share/keep/file.conf" 2>/dev/null)" 'user-data'
ok 'Windows: 不留 .local 缓存记录' "$(grep -c '/\.local' "$cache" || true)" '0'
ok 'Windows: 不报 missing / 不提示 skip' "$(win_run install .local | grep -c '\.local' || true)" '0'
ok 'Windows: install .local 退出码 0' "$(win_run install .local >/dev/null; echo $?)" '0'
rm -rf "$home/.local"

echo '== 缺命令时可见 =='
rm -f "$sb/bin/quickshell"
ok 'install 提示 missing' "$(run install .config/noctalia | head -1)" \
    'skip   .config/noctalia (missing quickshell)'
ok 'done 行统计 skipped' "$(run install .config/noctalia | tail -1 | grep -o '(1 skipped: missing command)')" \
    '(1 skipped: missing command)'
# 只数本次运行的跳过项：缓存里的旧 skip 记录不该让后续 install 也报 skipped
run install .config/noctalia >/dev/null 2>&1
ok 'skipped 计数不随缓存累加' "$(run install .zshrc | tail -1 | grep -c 'skipped' || true)" '0'
printf '#!/bin/sh\n' >"$sb/bin/quickshell"
chmod +x "$sb/bin/quickshell"
run install .config/noctalia >/dev/null
ok '命令补齐后 skip 记录转为 link' "$(grep -c "^link	$home/.config/noctalia" "$cache")" '1'
run uninstall >/dev/null

echo '== 子路径装过、再整目录链接：dir 记录必须被 link 记录替换 =='
run install .config/niri/config.kdl >/dev/null
ok '先只装子文件' "$(grep -c "^dir	$home/.config/niri$" "$cache")" '1'
run install .config/niri >/dev/null
ok '整目录链接建好了' "$([[ -L $home/.config/niri ]] && echo 软链 || echo 不是软链)" '软链'
ok '缓存里是 link 记录' "$(grep -c "^link	$home/.config/niri$" "$cache")" '1'
ok '不再留 dir 记录' "$(grep -c "^dir	$home/.config/niri$" "$cache" || true)" '0'
# 子文件记录也不能留着：整目录链接后它已不是软链，留着就是幽灵条目
ok '不再留子文件记录' "$(grep -c "	$home/.config/niri/config.kdl$" "$cache" || true)" '0'
ok '再装一次不新建链接' "$(run install .config/niri | tail -1 | grep -o '[0-9]* new link')" '0 new link'
run uninstall >/dev/null
ok '范围 uninstall 后无残留链接' "$(links)" '0'

# 升级前遗留的旧缓存：dir 记录 + 目录已被替换成软链，也必须被修正
run install .config/niri/config.kdl >/dev/null
mv "$home/.config/niri" "$sb/niri-dir-aside"
ln -s "$sb/repo/configs/.config/niri" "$home/.config/niri" 2>/dev/null ||
    MSYS=winsymlinks:nativestrict ln -s "$sb/repo/configs/.config/niri" "$home/.config/niri"
rm -rf "$sb/niri-dir-aside"
run install .config/niri >/dev/null
ok '遗留 dir 记录被替换成 link' "$(grep -c "^link	$home/.config/niri$" "$cache")" '1'
run uninstall >/dev/null
ok '清理后无残留链接' "$(links)" '0'

echo '== dry-run 与实装的备份路径一致 =='
# 必须先确认 ~/.config/niri 是真实目录：上一条用例可能把它留成了整目录软链，那样 echo 会写进仓库
[[ -L $home/.config/niri ]] && rm -f "$home/.config/niri"
rm -rf "$home/.config/niri"
mkdir -p "$home/.config/niri"
echo mine >"$home/.config/niri/config.kdl"
dry=$(run dry-run .config/niri | grep -o 'dotsave-backup/[0-9]*-[0-9]*/.*')
real=$(run install .config/niri | grep -o 'dotsave-backup/[0-9]*-[0-9]*/.*')
strip() { printf '%s' "$1" | sed -E 's#^dotsave-backup/[0-9]{8}-[0-9]{6}-[0-9]+##'; }
ok '备份子路径一致' "$(strip "$dry")" "$(strip "$real")"
latest_backup() {
    local d name
    name=$(
        for d in "$home/.cache/dotsave-backup"/*/; do
            [[ -d $d ]] || continue
            d=${d%/}
            printf '%s\n' "${d##*/}"
        done | sort -t- -k1,1 -k2,2 -k3,3n | tail -1
    )
    printf '%s/%s/' "$home/.cache/dotsave-backup" "$name"
}
ok '原有内容被保留' "$(cat "$(latest_backup).config/niri/config.kdl")" 'mine'

echo '== restore 把备份放回原位 =='
backup_dir=$(latest_backup) # "mine" 在上一条用例的实装备份里（按时间戳排序取最新）
run uninstall >/dev/null
run restore "$backup_dir" >/dev/null
ok '文件已恢复' "$(cat "$home/.config/niri/config.kdl")" 'mine'
# 带范围时必须能下钻（曾因目录层被 in_scope 拦掉而静默 restored 0 entries）
run uninstall >/dev/null
rm -f "$home/.config/niri/config.kdl"
ok '带目录范围能恢复' "$(run restore "$backup_dir" .config/niri | grep -c '^restore ')" '1'
ok '带目录范围内容正确' "$(cat "$home/.config/niri/config.kdl")" 'mine'
rm -f "$home/.config/niri/config.kdl"
ok '带文件范围能恢复' "$(run restore "$backup_dir" .config/niri/config.kdl | grep -c '^restore ')" '1'
rm -f "$home/.config/niri/config.kdl"
ok '带 configs/./ 前缀的范围能恢复' \
    "$(run restore "$backup_dir" 'configs/./.config/niri' | grep -c '^restore ')" '1'
# 源已经从 configs/ 删掉时，带范围恢复必须仍然可用
mv "$sb/repo/configs/.config/niri" "$sb/niri-aside"
rm -f "$home/.config/niri/config.kdl"
ok '源已从 configs 删除时仍能带范围恢复' \
    "$(run restore "$backup_dir" .config/niri | grep -c '^restore ')" '1'
mv "$sb/niri-aside" "$sb/repo/configs/.config/niri"
ok '拒绝备份里不存在的范围' "$(run restore "$backup_dir" .nosuch >/dev/null; echo $?)" '1'
# 只在 configs/ 里存在、备份里没有的范围：什么都恢复不了，必须报错而不是 restored 0
ok '拒绝备份里没有、只在 configs 里有的范围' \
    "$(run restore "$backup_dir" .gitconfig >/dev/null 2>&1; echo $?)" '1'
ok '目标不存在时 restore 不会报 nothing restored' \
    "$(rm -f "$home/.config/niri/config.kdl"; run restore "$backup_dir" | grep -c 'nothing restored' || true)" '0'
ok '目标不存在时 restore 确实恢复了内容' "$(cat "$home/.config/niri/config.kdl")" 'mine'
rm -f "$home/.config/niri/config.kdl"
ok 'restore . 按全量恢复' "$(run restore "$backup_dir" . | grep -c '^restore ')" '1'
rm -f "$home/.config/niri/config.kdl"
ok 'restore configs 按全量恢复' "$(run restore "$backup_dir" configs | grep -c '^restore ')" '1'
# 目标位置已有普通文件、全部被跳过时不能静默 exit 0
rm -f "$home/.config/niri/config.kdl"
mkdir -p "$home/.config/niri"
printf 'occupied\n' >"$home/.config/niri/config.kdl"
ok '全被跳过时给出提示' \
    "$(run restore "$backup_dir" .config/niri | grep -c 'nothing restored' || true)" '1'
ok '被跳过时不覆盖原文件' "$(cat "$home/.config/niri/config.kdl")" 'occupied'
rm -f "$home/.config/niri/config.kdl"
ok '拒绝备份目录之外的源' "$(run restore /etc >/dev/null; echo $?)" '1'
ok '拒绝 restore 的越界范围' "$(run restore "$backup_dir" ../configs >/dev/null; echo $?)" '1'

# 没 uninstall 就 restore：目标在仓库内，绝不能删源文件、也不能把备份写进工作区
echo user >"$sb/repo/configs/.config/niri/only-in-repo.conf"
mkdir -p "$home/.config/niri"
echo private >"$home/.config/niri/private.conf"
backup_dir2=$(run install .config/niri | grep -o 'dotsave-backup/[0-9-]*' | head -1)
rm -f "$sb/repo/configs/.config/niri/only-in-repo.conf"
run restore "$home/.cache/$backup_dir2" >/dev/null 2>&1
ok 'restore 不写入仓库工作区' \
    "$([[ -e $sb/repo/configs/.config/niri/private.conf ]] && echo 写进了仓库 || echo 未写)" '未写'
run uninstall >/dev/null

# 同一场景但备份里有嵌套子目录：目录分支也要先判断，否则 mkdir 会建进仓库
# 先把 ~/.config/niri 恢复成真实目录（上一条用例把它留成了指向仓库的目录软链，
# 否则 mkdir -p 会直接把 nested/ 建进仓库，restore 根本没参与）
if [[ -L $home/.config/niri ]]; then rm -f "$home/.config/niri"; fi
mkdir -p "$home/.config/niri/nested"
echo deep >"$home/.config/niri/nested/deep.conf"
backup_dir3=$(run install .config/niri | grep -o 'dotsave-backup/[0-9-]*' | head -1)
run uninstall >/dev/null
ok 'restore 之前仓库里没有 nested' \
    "$([[ -e $sb/repo/configs/.config/niri/nested ]] && echo 已污染 || echo 未污染)" '未污染'
run install .config/niri >/dev/null # 目标重新变回指向仓库的目录软链
run restore "$home/.cache/$backup_dir3" >/dev/null 2>&1
ok 'restore 不往仓库写嵌套目录' \
    "$([[ -e $sb/repo/configs/.config/niri/nested ]] && echo 写进了仓库 || echo 未写)" '未写'
run uninstall >/dev/null
ok '拒绝备份根目录（层级错位）' "$(run restore "$home/.cache/dotsave-backup" >/dev/null; echo $?)" '1'

echo '== configs/ 里的软链与 Windows 脚本命令 =='
# configs/ 里的软链不受支持，但必须明确提示（曾经静默 done: 0 new link(s)）
MSYS=winsymlinks:nativestrict ln -s "$sb/repo/configs/.zshrc" "$sb/repo/configs/.config/linkedapp" 2>/dev/null ||
    ln -s "$sb/repo/configs/.zshrc" "$sb/repo/configs/.config/linkedapp"
ok 'configs 内的软链被提示而不是静默跳过' \
    "$(run install .config/linkedapp | grep -c 'symlink inside configs/')" '1'
rm -f "$sb/repo/configs/.config/linkedapp"
# Windows 上 npm/npx 只有 .cmd（Git Bash 里没有执行位），不能让 .npmrc 因 missing npm 被跳过。
# 注意不能写 shebang：Cygwin 会给带 #! 的文件自动补 +x，那样这条断言就失去意义了
# 必须先把可执行的 npm 藏起来，并且 PATH 只留沙箱里的小工具目录：
# 宿主机 /usr/bin 上常常有真的 npm（例如 Linux 的 nodejs 包），否则这个用例根本测不到 .cmd 分支
clean_bin="$sb/clean-bin"
mkdir -p "$clean_bin"
for c in bash uname dirname date basename find readlink mkdir rm mv ln cp cat; do
    src=$(command -v "$c" 2>/dev/null || true)
    [[ -n $src ]] || continue
    printf '#!/bin/sh\nexec "%s" "$@"\n' "$src" >"$clean_bin/$c"
    chmod +x "$clean_bin/$c"
done
mv "$sb/bin/npm" "$sb/npm-real"
printf 'npm cli shim\n' >"$sb/bin/npm.cmd"
ok 'Windows 上 .cmd 脚本也算有命令' \
    "$(PATH="$uname_stub:$sb/bin:$clean_bin" bash "$cfg" dry-run .npmrc 2>&1 | grep -c 'missing npm')" '0'
ok 'POSIX 上不可执行的 .cmd 不算有命令' \
    "$(PATH="$uname_posix:$sb/bin:$clean_bin" bash "$cfg" dry-run .npmrc 2>&1 | grep -c 'missing npm')" '1'
ok '.cmd 脚本之外仍然要求可执行' \
    "$(PATH="$sb/bin:$clean_bin" bash "$cfg" dry-run .gitconfig >/dev/null 2>&1; echo $?)" '0'
rm -f "$sb/bin/npm.cmd"
mv "$sb/npm-real" "$sb/bin/npm"

echo '== macOS/BSD 可移植性约束 =='
ok 'config.sh 不使用 GNU 专属 mv -T' \
    "$(grep -cE '(^|[[:space:]])mv[[:space:]]+-[^[:space:]]*T' "$repo_root/config.sh" || true)" '0'
ok 'tests/invariants.sh 不使用 GNU 专属 find -printf' \
    "$(grep -v '^[[:space:]]*#' "$repo_root/tests/invariants.sh" | grep -c -- '-printf' || true)" '0'

# 父目录被一个普通文件占住：只跳过受影响的条目，其余照装、缓存必须落地
# （曾经在 exit 阶段二次 die，已建的链接全部变成无记录的孤儿）
# 用 .ssh 而不是 .local：Windows 上 .local 整棵被跳过，测不到阻塞分支
blocked="$sb/home-blocked"
mkdir -p "$blocked"
printf 'not a dir\n' >"$blocked/.ssh"
DOTSAVE_HOME="$blocked" bash "$cfg" install >/dev/null 2>&1
blocked_rc=$?
ok '父目录被文件占住时退出码为 0' "$blocked_rc" '0'
ok '父目录被占住的条目被提示' \
    "$(DOTSAVE_HOME="$blocked" bash "$cfg" install 2>&1 | grep -c 'parent .* is not a directory')" '1'
ok '其余链接照建' \
    "$([[ -L $blocked/.gitconfig ]] && echo 已建 || echo 未建)" '已建'
DOTSAVE_HOME="$blocked" bash "$cfg" uninstall >/dev/null 2>&1
ok '未落地的缓存不再导致孤儿链接' \
    "$(find "$blocked" -type l -print | wc -l | tr -d ' ')" '0'

# 父目录是悬空软链：同样只跳过受影响条目，不能 mkdir -p 失败打断整次 install
dangling_sb="$sb/home-dangling"
mkdir -p "$dangling_sb" "$sb/dangling-target"
MSYS=winsymlinks:nativestrict ln -s "$sb/dangling-target" "$dangling_sb/.config" 2>/dev/null ||
    ln -s "$sb/dangling-target" "$dangling_sb/.config"
rmdir "$sb/dangling-target"
dangling_out=$(DOTSAVE_HOME="$dangling_sb" bash "$cfg" install .config/niri 2>&1)
dangling_rc=$?
ok '父目录是悬空软链时退出码为 0' "$dangling_rc" '0'
ok '父目录是悬空软链时被跳过' \
    "$(printf '%s\n' "$dangling_out" | grep -c 'parent .* is not a directory')" '1'
ok '父目录是悬空软链时不报 unbound variable' \
    "$(printf '%s\n' "$dangling_out" | grep -c 'unbound variable' || true)" '0'

# 批量建链失败时进入收尾：不能在循环内清空 pending 数组后继续迭代触发 unbound variable
badbin="$sb/badbin"
mkdir -p "$badbin"
printf '#!/bin/sh\nexit 1\n' >"$badbin/ln"
chmod +x "$badbin/ln"
echo a >"$sb/repo/configs/.config/niri/review-a.kdl"
echo b >"$sb/repo/configs/.config/niri/review-b.kdl"
echo z >"$sb/repo/configs/.config/niri/zzz.kdl"
badln_home="$sb/home-badln"
mkdir -p "$badln_home/.config/niri"
echo user >"$badln_home/.config/niri/zzz.kdl"
badln_out=$(DOTSAVE_HOME="$badln_home" PATH="$badbin:$PATH" bash "$cfg" \
    install .config/niri/review-a.kdl .config/niri/review-b.kdl .config/niri/zzz.kdl 2>&1)
badln_rc=$?
ok '批量建链失败时收尾不报 unbound variable' \
    "$(printf '%s\n' "$badln_out" | grep -c 'unbound variable' || true)" '0'
ok '批量建链失败时给出创建软链错误' \
    "$(printf '%s\n' "$badln_out" | grep -c 'failed to create symlink' || true)" '1'
ok '批量建链失败时退出码非 0' "$badln_rc" '1'
rm -f "$sb/repo/configs/.config/niri/review-a.kdl" \
    "$sb/repo/configs/.config/niri/review-b.kdl" \
    "$sb/repo/configs/.config/niri/zzz.kdl"

# 手写的备份目录名不能被 prune 当成“最新一次”而删掉真正的备份
manual5="$home/.cache/dotsave-backup/manual5"
mkdir -p "$manual5"
run prune >/dev/null 2>&1
ok 'prune 不动手写的备份目录名' \
    "$([[ -d $manual5 ]] && echo 保留 || echo 被删)" '保留'
# prune 默认只保留最近一次：真正的时间戳目录必须只剩 1 个（手写名字不参与计数）
ok 'prune 保留最近一次时间戳备份' \
    "$(ls -d "$home/.cache/dotsave-backup"/*/ 2>/dev/null | grep -c '/[0-9]')" '1'
rm -rf "$manual5"

# 同一秒内的备份靠 pid 区分，pid 必须按数字比较：字典序会把 -999 当成比 -1000 更新
pid_sb="$sb/pidorder"
mkdir -p "$pid_sb/.cache/dotsave-backup"
for d in 20261220-120000-100 20261220-120000-999 20261220-120000-1000; do
    mkdir -p "$pid_sb/.cache/dotsave-backup/$d"
done
DOTSAVE_HOME="$pid_sb" bash "$cfg" prune 1 >/dev/null 2>&1
ok 'prune 按数字比较 pid，保留同秒内最新的备份' \
    "$(ls "$pid_sb/.cache/dotsave-backup" | tr '\n' ' ')" '20261220-120000-1000 '

# 用户自己建的目录软链：restore 不能穿过去写；软链本身被挪进隔离区，备份内容落在原位
outside="$sb/outside"
mkdir -p "$outside"
manual6="$home/.cache/dotsave-backup/manual6/.config/niri"
mkdir -p "$manual6"
echo fresh >"$manual6/new.conf"
[[ -L $home/.config/niri ]] && rm -f "$home/.config/niri"
rm -rf "$home/.config/niri"
MSYS=winsymlinks:nativestrict ln -s "$outside" "$home/.config/niri" 2>/dev/null || ln -s "$outside" "$home/.config/niri"
run restore "${manual6%/.config/niri}" .config/niri >/dev/null 2>&1
ok 'restore 不穿透用户软链写文件' \
    "$([[ -e $outside/new.conf ]] && echo 写穿了 || echo 未穿透)" '未穿透'
# [[ ]] 里不做通配符展开，必须用 find 判断隔离区里有没有这份软链
ok 'restore 把用户软链挪进隔离区' \
    "$(find "$home/.cache/dotsave-quarantine" -path '*/.config/niri' -type l -print | wc -l | tr -d ' ')" '1'
ok 'restore 在原位写入备份内容' "$(cat "$home/.config/niri/new.conf")" 'fresh'
rm -rf "$home/.config/niri" "$home/.cache/dotsave-quarantine"

# 目标父级在 HOME 里是用户软链：restore 不能顺着它写，软链本身挪进隔离区
outside2="$sb/outside2"
mkdir -p "$outside2"
rm -rf "$home/.config/foo"
MSYS=winsymlinks:nativestrict ln -s "$outside2" "$home/.config/foo" 2>/dev/null || ln -s "$outside2" "$home/.config/foo"
rm -rf "$home/.cache/dotsave-backup/m11"
mkdir -p "$home/.cache/dotsave-backup/m11/.config/foo"
echo leak >"$home/.cache/dotsave-backup/m11/.config/foo/x.conf"
run restore "$home/.cache/dotsave-backup/m11" .config/foo >/dev/null 2>&1
ok 'restore 不顺着用户软链写到 $HOME 之外' \
    "$([[ -e $outside2/x.conf ]] && echo 写穿了 || echo 未穿透)" '未穿透'
ok 'restore 把用户软链挪进隔离区' \
    "$(find "$home/.cache/dotsave-quarantine" -path '*/.config/foo' -type l -print | wc -l | tr -d ' ')" '1'
rm -rf "$home/.config/foo" "$home/.cache/dotsave-backup/m11"

# 父路径被一个普通文件占住：restore 只跳过受影响的条目，其余照恢复，退出码 0
blocked2="$sb/home-blocked2"
mkdir -p "$blocked2/.cache/dotsave-backup/m10/.config/niri"
echo deep >"$blocked2/.cache/dotsave-backup/m10/.config/niri/config.kdl"
echo shallow >"$blocked2/.cache/dotsave-backup/m10/.zshrc"
printf 'not a dir\n' >"$blocked2/.config"
out=$(DOTSAVE_HOME="$blocked2" bash "$cfg" restore "$blocked2/.cache/dotsave-backup/m10" 2>&1)
ok 'restore 遇到非目录父级时只跳过该条目' \
    "$(printf '%s\n' "$out" | grep -c 'parent .* is not a directory')" '1'
ok 'restore 不受影响的条目仍然恢复' "$(cat "$blocked2/.zshrc" 2>/dev/null)" 'shallow'
ok 'restore 遇到非目录父级时退出码为 0' \
    "$(DOTSAVE_HOME="$blocked2" bash "$cfg" restore "$blocked2/.cache/dotsave-backup/m10" >/dev/null 2>&1; echo $?)" '0'

# 老版本把用户软链放在 <备份>/.restore/：它不是备份内容，不能被还原到 ~/.restore/
manual7="$home/.cache/dotsave-backup/manual7"
mkdir -p "$manual7/.restore"
echo orphan >"$manual7/.restore/.zshrc"
run restore "$manual7" >/dev/null 2>&1
ok 'restore 不还原 .restore 隔离区' \
    "$([[ -e $home/.restore ]] && echo 还原了 || echo 跳过)" '跳过'
rm -rf "$manual7"

# 被隔离的用户软链要落到 dotsave-quarantine，而不是混进备份（备份可能被 prune 删掉）
run install .zshrc >/dev/null
quarantine="$home/.cache/dotsave-quarantine"
rm -rf "$quarantine"
mkdir -p "$sb/mydots"
if [[ -L $home/.zshrc ]]; then rm -f "$home/.zshrc"; fi
MSYS=winsymlinks:nativestrict ln -s "$sb/mydots/zshrc" "$home/.zshrc" 2>/dev/null || ln -s "$sb/mydots/zshrc" "$home/.zshrc"
manual8="$home/.cache/dotsave-backup/manual8"
mkdir -p "$manual8"
echo frombackup >"$manual8/.zshrc"
run restore "$manual8" >/dev/null 2>&1
ok '用户软链被挪进 dotsave-quarantine' \
    "$(find "$quarantine" -name .zshrc -type l -print | wc -l | tr -d ' ')" '1'
ok '备份内容已放回原位' "$(cat "$home/.zshrc")" 'frombackup'
rm -rf "$manual8" "$quarantine"
run uninstall >/dev/null

echo '== restore 必须维护缓存（否则留下孤儿链接或幽灵记录）=='
run uninstall >/dev/null
# 上一个用例的 restore 还原了一份普通文件；这里要测“从备份还原成软链”，先清掉它
rm -f "$home/.zshrc"
manual2="$home/.cache/dotsave-backup/manual2"
mkdir -p "$manual2"
MSYS=winsymlinks:nativestrict ln -s "$sb/repo/configs/.zshrc" "$manual2/.zshrc" 2>/dev/null ||
    ln -s "$sb/repo/configs/.zshrc" "$manual2/.zshrc"
run restore "$manual2" >/dev/null 2>&1
ok 'restore 重建的软链被记入缓存' "$(grep -c "^link	$home/.zshrc$" "$cache" || true)" '1'
run uninstall >/dev/null
ok 'restore 之后 uninstall 能删掉它（不留孤儿）' "$(links)" '0'
# 目标被换成普通文件：link 记录必须消失，否则缓存里留下“记录有、软链没有”的幽灵条目
run install .zshrc >/dev/null
manual3="$home/.cache/dotsave-backup/manual3"
mkdir -p "$manual3"
echo plain >"$manual3/.zshrc"
run restore "$manual3" >/dev/null 2>&1
ok 'restore 换成普通文件后不留 link 记录' "$(grep -c "^link	$home/.zshrc$" "$cache" || true)" '0'
ok '缓存 link 记录数与实存软链一致' "$(grep -c '^link' "$cache" || true)" "$(links)"
run uninstall >/dev/null
# restore 为不在缓存里的路径新建目录：必须记成 dir，否则 uninstall 永远清不掉
fresh2="$sb/home3"
mkdir -p "$fresh2" "$fresh2/.cache/dotsave-backup/manual4/.config/deep"
echo deep >"$fresh2/.cache/dotsave-backup/manual4/.config/deep/x.conf"
DOTSAVE_HOME="$fresh2" bash "$cfg" restore "$fresh2/.cache/dotsave-backup/manual4" >/dev/null 2>&1
ok 'restore 新建的目录被记为 dir' "$(grep -c "^dir	$fresh2/.config/deep$" "$fresh2/.cache/dotsave" || true)" '1'
rm -f "$fresh2/.config/deep/x.conf"
DOTSAVE_HOME="$fresh2" bash "$cfg" uninstall >/dev/null 2>&1
ok 'uninstall 清理 restore 新建的空目录' "$([[ -d $fresh2/.config/deep ]] && echo 残留 || echo 已清理)" '已清理'

# 备份里的软链：cp -a 在 Git Bash 下会失败，必须用 link_force 重建
manual="$home/.cache/dotsave-backup/manual"
mkdir -p "$manual"
run install .zshrc >/dev/null
mv "$home/.zshrc" "$manual/.zshrc"
ok '备份里已放好软链' "$([[ -L $manual/.zshrc ]] && echo 是 || echo 否)" '是'
ok '备份里的软链被还原成软链' \
    "$(run restore "$manual" >/dev/null 2>&1; [[ -L $home/.zshrc ]] && echo 软链 || echo 不是软链)" '软链'
run uninstall >/dev/null
rm -rf "$manual"

# 备份里相对软链的目标以 - 开头：ln 不能把它当成选项
manual_dash="$home/.cache/dotsave-backup/manual-dash"
mkdir -p "$manual_dash"
MSYS=winsymlinks:nativestrict ln -s -- '-bar' "$manual_dash/.zshrc" 2>/dev/null ||
    ln -s -- '-bar' "$manual_dash/.zshrc"
dash_rc=0
run restore "$manual_dash" >/dev/null 2>&1 || dash_rc=$?
ok 'restore 接受以 - 开头的相对软链目标' "$dash_rc" '0'
ok '相对软链目标保持原样' "$(readlink "$home/.zshrc" 2>/dev/null || true)" '-bar'
rm -f "$home/.zshrc"
rm -rf "$manual_dash"

echo '== 仓库搬家后 uninstall 仍识别旧根链接 =='
move_old="$sb/move-old"
move_new="$sb/move-new"
move_home="$sb/home-move"
mkdir -p "$move_old/configs/.config/niri" "$move_home"
cp "$repo_root/config.sh" "$move_old/config.sh"
echo moved >"$move_old/configs/.config/niri/config.kdl"
printf '# zsh\n' >"$move_old/configs/.zshrc"
DOTSAVE_HOME="$move_home" bash "$move_old/config.sh" install .config/niri .zshrc >/dev/null 2>&1
mv "$move_old" "$move_new"
move_rc=0
DOTSAVE_HOME="$move_home" bash "$move_new/config.sh" uninstall .zshrc >/dev/null 2>&1 || move_rc=$?
ok '搬家后范围 uninstall 成功' "$move_rc" '0'
ok '搬家后范围 uninstall 删除范围内旧链接' \
    "$([[ -L $move_home/.zshrc ]] && echo 残留 || echo 已删)" '已删'
ok '搬家后范围 uninstall 保留范围外旧链接记录' \
    "$(grep -c "$move_home/.config/niri$" "$move_home/.cache/dotsave" 2>/dev/null || true)" '1'
move_rc=0
DOTSAVE_HOME="$move_home" bash "$move_new/config.sh" uninstall >/dev/null 2>&1 || move_rc=$?
ok '搬家后再次全量 uninstall 成功' "$move_rc" '0'
ok '搬家后全量 uninstall 删除剩余旧链接' \
    "$([[ -L $move_home/.config/niri ]] && echo 残留 || echo 已删)" '已删'
ok '搬家后 uninstall 不留下 link 记录' \
    "$(cat "$move_home/.cache/dotsave" 2>/dev/null | grep -c '^link' || true)" '0'

echo '== 旧格式缓存（无 # root=）兼容 =='
run install .gitconfig >/dev/null
printf '%s\n' "$home/.gitconfig" >"$cache"
run uninstall >/dev/null
ok '旧格式也能卸载' "$(links)" '0'

echo '== 并发运行不会漏删 =='
run install >/dev/null
# 造一个持锁进程还活着的锁（用测试自己 shell 的 pid），另一个进程必须被拒
mkdir -p "$cache.lock"
printf '%s\n' "$$" >"$cache.lock/pid"
mkdir -p "$home/.cache/dotsave-backup/20261220-120000-100" \
    "$home/.cache/dotsave-backup/20261220-120000-999"
ok '持锁时 prune 也被拒' "$(run prune >/dev/null; echo $?)" '1'
ok '被拒的 prune 不删除备份' \
    "$([[ -d $home/.cache/dotsave-backup/20261220-120000-100 && -d $home/.cache/dotsave-backup/20261220-120000-999 ]] && echo 保留 || echo 被删)" '保留'
ok '持锁时另一个进程被拒' "$(run install >/dev/null; echo $?)" '1'
# 被拒的一方不能删掉持锁方的锁，否则锁形同虚设
ok '被拒时没有删掉别人的锁' "$([[ -d $cache.lock ]] && echo 在 || echo 没了)" '在'
ok '被拒时缓存未被改动' "$(grep -c '^link' "$cache")" "$(links)"
rm -rf "$cache.lock"
# 锁目录刚建好、pid 还没写完：不能当成陈旧锁抢走（否则两个进程同时写缓存）
mkdir -p "$cache.lock"
sleep 30 &
holder_pid=$!
( sleep 0.05; printf '%s\n' "$holder_pid" >"$cache.lock/pid" ) &
writer_pid=$!
race_rc=0
run install >/dev/null || race_rc=$?
wait "$writer_pid" 2>/dev/null || true
kill "$holder_pid" 2>/dev/null || true
wait "$holder_pid" 2>/dev/null || true
ok '正在获取的锁不被当成陈旧锁抢走' "$race_rc" '1'
ok '抢锁失败时没有删除别人的锁目录' "$([[ -f $cache.lock/pid ]] && echo 在 || echo 没了)" '在'
rm -rf "$cache.lock"
# 持锁进程已经死掉（被 SIGKILL 等）：必须自动接管，不让用户手动删目录
mkdir -p "$cache.lock"
printf '%s\n' 999999 >"$cache.lock/pid"
ok '接管陈旧锁' "$(run install | tail -1 | grep -c 'new link(s)')" '1'
ok '运行结束后锁已释放' "$([[ -d $cache.lock ]] && echo 残留 || echo 已释放)" '已释放'
run uninstall >/dev/null
ok '并发后无孤儿链接' "$(links)" '0'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
((fail == 0))
