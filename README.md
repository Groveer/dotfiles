# Personal Configurations

<a id="top"></a>

English | [中文](README.zh.md)

**You can have the same user experience as me in Archlinux**

## Desktop Environment（Native Wayland）

**Install packages in Archlinux (need aur):**

Some tools can also be installed from `cargo/pip/npm`.

1. shell

```bash
yay -S zsh fastfetch neovim kitty/ghotty
```

```bash
chsh -s /bin/zsh
```

2. fonts

```bash
yay -S ttf-maplemono-nf-cn
```

or

Download fonts from here: [MapleMono-NF-CN.zip](https://github.com/subframe7536/Maple-font/releases)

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

4. screen toolkit(noctalia-shell plugin)

```bash
yay -S tesseract tesseract-data-eng zbar translate-shell wf-recorder gifski
```

5. dependency

```bash
yay -S polkit-gnome xdg-desktop-portal-wlr parallel qt5-imageformats qt6-imageformats brightnessctl pamixer
```

6. theme

```bash
yay -S nwg-look qt5-wayland qt6-wayland sweet-gtk-theme-dark beautyline phinger-cursors
```

7. apps

```bash
yay -S google-chrome/firefox/zen-browser/vivaldi fcitx5
```

7. others

```bash
python -m venv ~/.venv
```

If you use amdgpu, can install:

```bash
pip install pyamdgpuinfo
```

## Init

1. Install all packages.
2. Run `./config.sh install`, it will initialize env.
3. Run `chsh -s /bin/zsh`.
4. Relogin user and run `startde w`.
5. If a target file already exists, `install` moves it into `~/.cache/dotsave-backup/` and continues; nothing needs to be deleted manually.

> [!NOTE]
> `./config.sh install` never deletes your files. If a file or directory already exists at the target path, it is moved to `~/.cache/dotsave-backup/<timestamp>/` and kept. Each run gets its own backup directory, so earlier backups are never overwritten.
>
> To install only part of the configs, append scopes such as `./config.sh install .pi .ssh`. A scope that does not exist under `configs/` is rejected. `./config.sh dry-run` shows what would happen without touching anything.

## Linking rule

A config is only linked when its program is actually installed. `config.sh` looks up the command from `dict` and requires a real executable file on disk (`command -v` alone is not enough, since it also matches shell builtins such as `[`). If the command is missing, the item is skipped and reported on stderr:

```
skip   .config/niri (missing niri)
done: 22 new link(s), 61 entries in ~/.cache/dotsave (33 skipped: missing command)
```

So installing only `pi` never leaves `~/.cargo` or `~/.config/niri` behind: those links appear the first time you run `./config.sh install` after installing `rustup`/`niri`. Nothing has to be cleaned up by hand.

## Windows

Windows is supported through Git Bash. The catch is that `HOME` is not reliable there: in the current shell it may point at one place while the real profile lives at another (this machine: `HOME=/c/Users/xxx` but the effective profile is `D:\guo`). So `config.sh` resolves the target in this order:

1. `DOTSAVE_HOME` — explicit override, always wins. Use it in tests and in scripts.
2. `USERPROFILE`, then `HOMEDRIVE`+`HOMEPATH`, then `HOME` — the first one that exists as a directory.
3. On Linux/macOS: `HOME`.

When the resolved path differs from `HOME`, it says so on stderr (`note: HOME resolved to /d/guo (was /c/Users/xxx)`), so you always know where the links went. Running `./config.sh install .pi` (with a scope) is still recommended on Windows: a full install touches dozens of paths.

Creating symlinks on Windows needs either Developer Mode or an elevated shell; otherwise `install` stops with `symlink was not created as a real link (enable Windows Developer Mode?)`.

`~/.local` is never touched on Windows: Git Bash puts `$HOME/.local/bin` on `PATH`, but symlinks there are not executable, and `$HOME` may resolve to a different drive than the one your tools look at. So `install` skips everything under `.local` silently on Windows (no link, no cache entry, no `missing` warning); Linux/macOS still links `configs/.local/bin/*` file by file.

## Backups

Each `install` writes into its own directory `~/.cache/dotsave-backup/<YYYYmmdd-HHMMSS>-<pid>/`, so earlier backups are never overwritten. They are never deleted automatically — prune them yourself:

```bash
./config.sh prune       # keep only the most recent backup
./config.sh prune 3     # keep the 3 most recent
```

## Run

run `startde w` in tty.

## Update

```bash
./config.sh uninstall
git pull --rebase
./config.sh install
```

## Uninstall

It is easy to rm the symbol, just run `./config.sh uninstall`. A single scope works too, e.g. `./config.sh uninstall .pi`. Backups in `~/.cache/dotsave-backup/` are left untouched.

## Restore

If you want your own files back after an install:

```bash
./config.sh uninstall                      # remove the symlinks first
./config.sh restore                        # list the available backups
./config.sh restore ~/.cache/dotsave-backup/20261219-044850-626   # put them back
```

`restore` copies the backup back to `$HOME` (the backup itself is kept) and only accepts one specific backup directory under `~/.cache/dotsave-backup/`. If you pass a scope, it must exist in that backup. Existing plain files at the target are skipped, not overwritten; run `./config.sh uninstall` first in that case. Any existing symlink at the target that is not managed by `config.sh` is moved to `~/.cache/dotsave-quarantine/<timestamp>-<pid>/` first; that quarantine directory is never pruned automatically, so clean it up manually if you no longer need those links.

## Nix & home-manager

1. install nix：

```bash
sh <(curl -L https://nixos.org/nix/install) --no-daemon
```

2. update config：

```bash
./config.sh install
```

3. install home-manager：

```bash
nix flake update
nix-shell -p home-manager
cd ~/.config/home-manager
home-manager switch --flake . --impure
```

4. clean disk space:

```bash
nix-collect-garbage -d
```

## Editor/IDE (Neovim)

### Developer Environment (Neovim config dependeies)

Install packages:

```bash
yay -S python npm
```

Init python:

```bash
python -m venv ~/.venv
```

When after update python, can update venv:

```bash
python -m venv --upgrade ~/.venv
```

Install rust:

```bash
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh
```

Update rust:

```bash
rustup update stable
```

Restart terminal will auto apply env.

`pip` and `npm` are just the basic environment configuration of neovim, it is highly recommended to use the `:checkhealth` command to see which commands are not installed after running the configuration of lua, you can continue to use the corresponding package management for installation!

### install neovim config

default use git ssh, if you use http, modify `.gitmodules`, set `url`:

```txt
https://github.com/groveer/nvvim.git
```

Update git submodule:

```bash
git submodule update --init
```

<div align="right">
  <br>
  <a href="#top"><kbd> <br>  <br> </kbd></a>
</div>

## Thanks to

1. [hyprdots](https://github.com/prasanthrangan/hyprdots): themes from here!
