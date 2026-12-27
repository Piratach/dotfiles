#!/usr/bin/env bash
#
# Installs zsh, neovim and tmux along with the configs in this repo.
# Works with Homebrew, apt, dnf, pacman, zypper and apk.
#
# Usage: ./install.sh [zsh] [nvim] [tmux]    (no arguments installs all three)
#
# Safe to re-run. Any config that would be overwritten is backed up first.
# Kept compatible with bash 3.2, which is what macOS ships.

set -eu

DOTFILES="$(cd "$(dirname "$0")" && pwd)"
BACKUP_DIR="$HOME/.dotfiles-backup/$(date +%Y%m%d-%H%M%S)"
NVIM_MIN_MINOR=11 # mason-lspconfig needs neovim 0.11+
APT_UPDATED=0
ORIGINAL_PATH="$PATH"

info() { printf '==> %s\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

usage() { echo "Usage: $0 [zsh] [nvim] [tmux]"; }

### Packages ###

detect_pkg_manager() {
    if [ "$(uname -s)" = Darwin ]; then
        have brew || die "Homebrew not found. Install it from https://brew.sh first."
        PM=brew
        return
    fi
    for PM in apt-get dnf pacman zypper apk brew; do
        if have "$PM"; then return; fi
    done
    die "No supported package manager found (apt-get, dnf, pacman, zypper, apk, brew)."
}

as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    else
        have sudo || die "Need root to run '$*', but sudo is not installed."
        sudo "$@"
    fi
}

pkg_install() {
    info "Installing: $*"
    case "$PM" in
        brew) brew install "$@" ;;
        apt-get)
            if [ "$APT_UPDATED" -eq 0 ]; then
                as_root apt-get update
                APT_UPDATED=1
            fi
            as_root apt-get install -y "$@"
            ;;
        dnf) as_root dnf install -y "$@" ;;
        pacman) as_root pacman -Syu --needed --noconfirm "$@" ;;
        zypper) as_root zypper --non-interactive install "$@" ;;
        apk) as_root apk add "$@" ;;
    esac
}

# ensure <command> [package]: install the package only if the command is missing
ensure() {
    have "$1" || pkg_install "${2:-$1}"
}

### Files ###

# install_file <source> <destination>: copy, backing up whatever is there
install_file() {
    src="$1"
    dest="$2"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        if diff -rq "$src" "$dest" >/dev/null 2>&1; then
            return
        fi
        mkdir -p "$BACKUP_DIR"
        mv "$dest" "$BACKUP_DIR/"
        info "Backed up $dest to $BACKUP_DIR/"
    fi
    mkdir -p "$(dirname "$dest")"
    cp -R "$src" "$dest"
}

# clone <url> <directory>: skip if it is already there
clone() {
    [ -d "$2" ] || git clone --depth 1 "$1" "$2"
}

### zsh ###

setup_zsh() {
    info "Setting up zsh"
    ensure zsh
    ensure git
    ensure curl

    omz="$HOME/.oh-my-zsh"
    clone https://github.com/ohmyzsh/ohmyzsh.git "$omz"
    clone https://github.com/sindresorhus/pure.git "$omz/pure"
    # Older versions of this script put the plugin in plugins/ instead
    if [ ! -d "$omz/plugins/zsh-autosuggestions" ]; then
        clone https://github.com/zsh-users/zsh-autosuggestions.git \
            "$omz/custom/plugins/zsh-autosuggestions"
    fi

    install_file "$DOTFILES/zshrc" "$HOME/.zshrc"
    install_file "$DOTFILES/aliases.sh" "$HOME/.aliases.sh"
    install_file "$DOTFILES/zsh_functions.sh" "$HOME/.zsh_functions.sh"

    case "${SHELL:-}" in
        */zsh) ;;
        *)
            info "Making zsh the default shell (may prompt for your password)"
            zsh_path="$(command -v zsh)"
            # macOS only accepts shells listed in /etc/shells
            if [ "$(uname -s)" = Darwin ]; then zsh_path=/bin/zsh; fi
            if ! have chsh || ! chsh -s "$zsh_path"; then
                warn "Could not change shell. Run manually: chsh -s $zsh_path"
            fi
            ;;
    esac
}

### neovim ###

nvim_is_new_enough() {
    have nvim || return 1
    version="$(nvim --version 2>/dev/null | sed -n '1s/^NVIM v\([0-9]*\.[0-9]*\).*/\1/p')"
    [ -n "$version" ] || return 1
    [ "${version%.*}" -gt 0 ] || [ "${version#*.}" -ge "$NVIM_MIN_MINOR" ]
}

# Official release build, for distros whose neovim package is too old
install_nvim_release() {
    [ "$(uname -s)" = Linux ] || die "Neovim 0.$NVIM_MIN_MINOR+ is required."
    case "$(uname -m)" in
        x86_64) arch=x86_64 ;;
        aarch64 | arm64) arch=arm64 ;;
        *) die "No neovim release for $(uname -m). Install 0.$NVIM_MIN_MINOR+ manually." ;;
    esac
    ensure curl
    ensure tar

    name="nvim-linux-$arch"
    info "Downloading the latest stable neovim release"
    tmp="$(mktemp -d)"
    curl -fL "https://github.com/neovim/neovim/releases/download/stable/$name.tar.gz" \
        -o "$tmp/$name.tar.gz"
    mkdir -p "$HOME/.local/opt" "$HOME/.local/bin"
    rm -rf "$HOME/.local/opt/$name"
    tar -xzf "$tmp/$name.tar.gz" -C "$HOME/.local/opt"
    rm -rf "$tmp"
    ln -sf "$HOME/.local/opt/$name/bin/nvim" "$HOME/.local/bin/nvim"
}

setup_nvim() {
    info "Setting up neovim"
    ensure git
    ensure curl
    ensure unzip # used by mason
    ensure rg ripgrep
    # pyright, which init.lua enables, is installed through npm
    if [ "$PM" = brew ]; then ensure npm node; else ensure npm; fi
    # Pick up a release build installed by a previous run
    PATH="$HOME/.local/bin:$PATH"

    if ! nvim_is_new_enough; then
        if [ "$PM" = brew ] && have nvim; then
            brew upgrade neovim
        elif ! have nvim; then
            pkg_install neovim
        fi
        hash -r
        nvim_is_new_enough || install_nvim_release
        hash -r
        nvim_is_new_enough || die "Could not get a working neovim 0.$NVIM_MIN_MINOR+."
    fi

    # Neovim treats an empty XDG_CONFIG_HOME as a relative path
    [ -n "${XDG_CONFIG_HOME:-}" ] || unset XDG_CONFIG_HOME
    config="${XDG_CONFIG_HOME:-$HOME/.config}/nvim"
    install_file "$DOTFILES/nvim" "$config"

    info "Restoring neovim plugins from lazy-lock.json"
    # Installing missing plugins rewrites the lockfile, so put the pinned one
    # back before restoring, and again afterwards so re-runs see no changes
    nvim --headless +qa
    cp "$DOTFILES/nvim/lazy-lock.json" "$config/lazy-lock.json"
    nvim --headless "+Lazy! restore" +qa
    cp "$DOTFILES/nvim/lazy-lock.json" "$config/lazy-lock.json"

    info "Building treesitter parsers (needs the tree-sitter CLI)"
    if ! have tree-sitter; then
        if [ "$PM" = brew ]; then
            brew install tree-sitter-cli
        else
            npm install -g --prefix "$HOME/.local" tree-sitter-cli
        fi
        hash -r
    fi
    nvim --headless "+lua require('nvim-treesitter').install({ 'markdown', 'markdown_inline', 'lua', 'vim', 'vimdoc', 'python', 'c', 'cpp', 'bash' }):wait(600000)" +qa

    info "Installing language servers"
    nvim --headless "+MasonInstall pyright" +qa
    echo
}

### tmux ###

setup_tmux() {
    info "Setting up tmux"
    ensure tmux
    ensure git

    # tmux.conf runs ~/.tmux/sensible.tmux
    sensible="$HOME/.tmux/plugins/tmux-sensible"
    clone https://github.com/tmux-plugins/tmux-sensible.git "$sensible"
    mkdir -p "$HOME/.tmux"
    [ -e "$HOME/.tmux/sensible.tmux" ] ||
        ln -sf "$sensible/sensible.tmux" "$HOME/.tmux/sensible.tmux"

    install_file "$DOTFILES/tmux.conf" "$HOME/.tmux.conf"
    install_file "$DOTFILES/tmux-status.conf" "$HOME/.tmux-status.conf"
}

### Main ###

main() {
    [ $# -gt 0 ] || set -- zsh nvim tmux

    # Check every argument before changing anything
    for target in "$@"; do
        case "$target" in
            zsh | nvim | tmux) ;;
            -h | --help) usage; exit 0 ;;
            *) usage >&2; die "Unknown target: $target" ;;
        esac
    done

    detect_pkg_manager
    for target in "$@"; do
        "setup_$target"
    done

    info "Done. Open a new terminal to pick up the changes."

    # An older system neovim would win if ~/.local/bin is not on PATH
    if [ -x "$HOME/.local/bin/nvim" ]; then
        case ":$ORIGINAL_PATH:" in
            *":$HOME/.local/bin:"*) ;;
            *) warn "Your current shell may run an older nvim. Start zsh, or add ~/.local/bin to the front of PATH." ;;
        esac
    fi
}

main "$@"
