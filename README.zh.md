# 个人配置

<a id="top"></a>

[English](README.md) | 中文

**在 Archlinux 上可以拥有与本人一致的体验**

## Desktop Environment（Native Wayland）

**在 Archlinux 上安装包（需要 aur）:**

一些工具可以通过`cargo/pip/npm`等工具来安装。

1. shell

```bash
yay -S zsh fastfetch neovim kitty/ghostty
```

```bash
chsh -s /bin/zsh
```

2. fonts

```bash
yay -S ttf-maplemono-nf-cn
```

或者

从这里下载 [MapleMono-NF-CN.zip](https://github.com/subframe7536/Maple-font/releases)

```bash
wget https://github.com/subframe7536/maple-font/releases/latest/download/MapleMono-NF-CN-unhinted.zip   # screen > 1080p
wget https://github.com/subframe7536/maple-font/releases/latest/download/MapleMono-NF-CN.zip            # screen <= 1080p
unzip MapleMono-NF-CN.zip -d MapleFont
sudo cp -r MapleFont /usr/share/fonts
sudo fc-cache -fv
```

3. shell

```bash
yay -S niri xwayland-satellite noctalia-shell libnotify pipewire-pulse wl-clipboard cliphist wlsunset power-profiles-daemon ddcutil
```

4. screen toolkit(noctalia-shell 插件)

```bash
yay -S tesseract tesseract-data-eng zbar translate-shell wf-recorder gifski
```

5. dependency

```bash
yay -S polkit-gnome xdg-desktop-portal-gnome parallel qt5-imageformats qt6-imageformats brightnessctl pamixer
```

6. theme

```bash
yay -S nwg-look qt5-wayland qt6-wayland sweet-gtk-theme-dark beautyline phinger-cursors
```

7. apps

```bash
yay -S google-chrome/firefox/zen-browser fcitx5-chinese-addons
```

7. others

```bash
python -m venv ~/.venv
```

如果使用amdgpu，可以安装：

```bash
pip install pyamdgpuinfo
```

## 初始化

1. 安装上面所有的包。
2. 运行 `./config.sh install`, 它会初始化环境变量，并且创建软链。
3. 运行 `chsh -s /bin/zsh`, 切换终端.
4. 重新登录并且运行 `startde w`.
5. 如果目标位置已有同名文件，`install` 会把它移到 `~/.cache/dotsave-backup/` 后继续，无需手动删除。

> [!NOTE]
> `./config.sh install` 不会删除任何文件。如果目标位置已有同名文件或目录，它会被移动到 `~/.cache/dotsave-backup/<时间戳>/` 保留，不会丢失；每次运行使用独立的备份目录，历史备份不会被覆盖。
>
> 只想安装部分配置时，可以在命令后追加范围，例如 `./config.sh install .pi .ssh`；范围必须存在于 `configs/` 下，否则会直接报错。`./config.sh dry-run` 可以先预演，不会改动任何东西。

## 链接规则

只有当对应的程序真的装了，才会创建软链。`config.sh` 用 `dict` 查出每项配置依赖的命令，并要求磁盘上存在真实的可执行文件（只看 `command -v` 不够，它会把 `[` 这类 shell 内建也当成命中）。命令缺失时该项会被跳过，并在 stderr 上明确报出来：

```
skip   .config/niri (missing niri)
done: 22 new link(s), 61 entries in ~/.cache/dotsave (33 skipped: missing command)
```

所以只装了 `pi` 时不会顺手建出 `~/.cargo`、`~/.config/niri` 这些链接：等你真正装了 `rustup`/`niri`，下一次 `./config.sh install` 会自动把它们链上，不需要手动清理。

## Windows

Windows 通过 Git Bash 支持。要注意 `HOME` 在那里并不可靠：当前 shell 里的 `HOME` 和真正的用户目录可能不是同一个地方（本机实测 `HOME=/c/Users/xxx`，实际生效的是 `D:\guo`）。因此 `config.sh` 按下面的顺序解析目标目录：

1. `DOTSAVE_HOME` —— 显式指定，优先级最高；写测试/脚本时用它。
2. `USERPROFILE`、`HOMEDRIVE`+`HOMEPATH`、`HOME` —— 取第一个真实存在的目录。
3. Linux/macOS 上直接用 `HOME`。

解析结果与 `HOME` 不一致时会在 stderr 提示（`note: HOME resolved to /d/guo (was /c/Users/xxx)`），所以链接建到了哪里一目了然。Windows 上仍建议带范围安装，例如 `./config.sh install .pi`，因为全量安装会改动几十个路径。

在 Windows 上创建软链需要开启开发者模式或用管理员权限，否则 `install` 会直接停下并提示 `symlink was not created as a real link (enable Windows Developer Mode?)`。

Windows 上完全不碰 `~/.local`：Git Bash 会把 `$HOME/.local/bin` 放进 `PATH`，但那里的软链执行不了，而且 `$HOME` 可能被解析到别的盘。因此 Windows 上 `install` 会静默跳过 `.local` 整棵子树（不建链、不入缓存、不报 `missing`）；Linux/macOS 上仍然按文件链接 `configs/.local/bin/*`。

## 备份清理

每次 `install` 都写入独立目录 `~/.cache/dotsave-backup/<YYYYmmdd-HHMMSS>-<pid>/`，历史备份不会被覆盖，也不会被自动删除，需要时自己清理：

```bash
./config.sh prune       # 只保留最近一次备份
./config.sh prune 3     # 保留最近 3 次
```

## 运行

在 tty 中执行`startde w`。

## 更新

```bash
./config.sh uninstall
git pull --rebase
./config.sh install
```

## 卸载

非常简单的删除初始化过程中创建的符号，只需要运行：`./config.sh uninstall`。也可以只卸载指定范围，例如 `./config.sh uninstall .pi`。卸载不会删除 `~/.cache/dotsave-backup/` 里备份的原有配置。

## 恢复

安装后想拿回自己的配置文件：

```bash
./config.sh uninstall                      # 先移除软链
./config.sh restore                        # 列出可用的备份
./config.sh restore ~/.cache/dotsave-backup/20261219-044850-626   # 放回原位
```

`restore` 会把备份复制回 `$HOME`（备份本身保留），并且只接受 `~/.cache/dotsave-backup/` 下某一个具体的备份目录；如果指定范围，该范围必须存在于这份备份里。目标位置已有普通文件时只会跳过、不会覆盖，这种情况请先运行 `./config.sh uninstall`。目标位置已有非本工具管理的软链时，会先把它移到 `~/.cache/dotsave-quarantine/<时间戳>-<pid>/`；该隔离区不会被 `prune` 自动清理，不需要时请自行删除。

## Nix & home-manager

1. 安装 nix：

```bash
sh <(curl -L https://nixos.org/nix/install) --no-daemon
```

2. 更新软链：

```bash
./config.sh install
```

3. 安装 home-manager：

```bash
nix flake update
nix-shell -p home-manager
cd ~/.config/home-manager
home-manager switch --flake . --impure
```

4. 清理空间：

```bash
nix-collect-garbage -d
```

## 编辑器 (Neovim)

### 开发环境 (Neovim 配置依赖)

安装包：

```bash
yay -S python npm
```

初始化 python：

```bash
python -m venv ~/.venv
```

Python 新版本升级时，可用命令升级：

```bash
python -m venv --upgrade ~/.venv
```

安装 rust：

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | RUSTUP_DIST_SERVER=https://mirrors.tuna.tsinghua.edu.cn/rustup sh
```

更新 rust：

```bash
rustup update stable
```

重启终端以应用的环境变量，使用`./config.sh install`脚本会自动使用国内源：

`pip`和`npm`只是 neovim 基本的环境配置，强烈建议跑完 lua 的配置后使用`:checkhealth`命令查看哪些命令未安装，可继续使用相应的包管理进行安装！

### 安装 neovim 配置

默认使用 ssh 协议，如果使用 http 协议，需要修改`.gitmodules`文件，设置`url`为:

```txt
https://github.com/groveer/nvvim.git
```

更新 git 子模块:

```bash
git submodule update --init
```

<div align="right">
  <br>
  <a href="#top"><kbd> <br>  <br> </kbd></a>
</div>

## Thanks to

1. [hyprdots](https://github.com/prasanthrangan/hyprdots)：主题来源于这里！
