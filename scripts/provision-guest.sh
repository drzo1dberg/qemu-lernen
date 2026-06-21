#!/usr/bin/env bash
#
# provision-guest.sh — run this INSIDE a freshly installed guest.
# Detects the package manager (apt-get -> Debian/Kali, pacman -> Arch/CachyOS),
# installs the CLI toolchain plus the QEMU/SPICE guest agents, and pulls in
# Michael's dotfiles so the guest feels like the Debian host.
#
# This script is meant to live next to the others under scripts/, but it is
# copied into the guest and run there (the guest has no repo checkout), so it
# must not depend on virsh, the host paths or a running libvirt.

set -euo pipefail

# Load shared helpers and config. The lib lives in scripts/lib/ next to us;
# when the file is copied into the guest the sibling lib must travel with it.
# The path is computed at runtime, so shellcheck cannot follow it without -x;
# silence the purely informational SC1091 about that.
# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

# --- defaults -----------------------------------------------------------------

DOTFILES_PATH=""               # local source (e.g. a virtiofs mount) — wins over URL
DOTFILES_REPO="$DOTFILES_URL"  # git remote, prefilled from config; --dotfiles-url overrides
WITH_DESKTOP=1                 # --no-desktop drops the GUI-only pieces (vdagent)

usage() {
  cat >&2 <<'EOF'
provision-guest.sh — Toolchain, Gast-Agenten und Dotfiles IM GAST einrichten.

IM GAST ausfuehren (nicht auf dem Host). Erkennt apt-get (Debian/Kali) oder
pacman (Arch/CachyOS), installiert die CLI-Toolchain plus Gast-Agenten und
holt die Dotfiles, damit sich der Gast wie der Debian-Host anfuehlt.

Aufruf:
  ./provision-guest.sh [--dotfiles-url URL] [--dotfiles-path DIR] [--no-desktop]

Optionen:
  --dotfiles-url URL    Git-Remote der Dotfiles (Default: $DOTFILES_URL).
  --dotfiles-path DIR   Lokales Dotfiles-Verzeichnis (z.B. virtiofs-Mount).
                        Hat Vorrang vor --dotfiles-url.
  --no-desktop          Nur die CLI-Schicht; keine Desktop-/SPICE-Teile.
  -y, --yes             Nicht nachfragen (nicht-interaktiv, ASSUME_YES=1).
  -h, --help            Diese Hilfe.

Beispiele:
  ./provision-guest.sh
  ./provision-guest.sh --dotfiles-path /mnt/workspace/dotfiles --no-desktop
  ./provision-guest.sh --dotfiles-url https://github.com/drzo1dberg/dotfiles.git -y
EOF
}

# --- argument parsing ---------------------------------------------------------

while [ $# -gt 0 ]; do
  case "$1" in
    --dotfiles-url)
      [ $# -ge 2 ] || die "--dotfiles-url braucht ein Argument (URL)."
      DOTFILES_REPO="$2"; shift 2 ;;
    --dotfiles-path)
      [ $# -ge 2 ] || die "--dotfiles-path braucht ein Argument (DIR)."
      DOTFILES_PATH="$2"; shift 2 ;;
    --no-desktop)
      WITH_DESKTOP=0; shift ;;
    -y|--yes)
      ASSUME_YES=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    --)
      shift; break ;;
    -*)
      err "Unbekannte Option: $1"; usage; exit 2 ;;
    *)
      err "Unerwartetes Argument: $1"; usage; exit 2 ;;
  esac
done

# ASSUME_YES may be set by the flag above or inherited from the environment;
# export it so common.sh's confirm() sees a single consistent value.
export ASSUME_YES="${ASSUME_YES:-0}"

# --- package manager detection ------------------------------------------------

# Sets PKG to "apt" or "pacman". apt-get first because Kali ships both names but
# is Debian-based; a pure Arch guest only has pacman.
detect_pkg() {
  if has apt-get; then
    PKG=apt
  elif has pacman; then
    PKG=pacman
  else
    die "Kein unterstuetzter Paketmanager gefunden (weder apt-get noch pacman)."
  fi
}

# --- privilege escalation -----------------------------------------------------

# Sets SUDO to "sudo" when not root, "" when already root. Package install and
# enabling units need root; we do not assume the user is root.
resolve_sudo() {
  if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
  elif has sudo; then
    SUDO="sudo"
  else
    die "Brauche root oder sudo zum Installieren von Paketen."
  fi
}

# --- package install ----------------------------------------------------------

# Debian/Kali package set. fd-find and bat install the binaries as fdfind and
# batcat on Debian — the dotfiles know that, hence the note below.
DEB_PKGS=(git curl fzf fd-find ripgrep bat tmux jq neovim build-essential
          spice-vdagent qemu-guest-agent)
# Arch/CachyOS package set. Here the binaries are simply fd and bat.
ARCH_PKGS=(git curl fzf fd ripgrep bat tmux jq neovim base-devel
           spice-vdagent qemu-guest-agent)

install_packages() {
  local -a pkgs
  if [ "$PKG" = apt ]; then
    pkgs=("${DEB_PKGS[@]}")
  else
    pkgs=("${ARCH_PKGS[@]}")
  fi

  # Drop the desktop-only pieces when the guest stays headless.
  if [ "$WITH_DESKTOP" -eq 0 ]; then
    local -a filtered=()
    local p
    for p in "${pkgs[@]}"; do
      [ "$p" = spice-vdagent ] && continue
      filtered+=("$p")
    done
    pkgs=("${filtered[@]}")
  fi

  section "Pakete installieren ($PKG)"
  info "Zu installieren: ${pkgs[*]}"
  confirm "Diese Pakete jetzt installieren?" || die "Abgebrochen."

  if [ "$PKG" = apt ]; then
    $SUDO apt-get update
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y "${pkgs[@]}"
  else
    # --needed keeps the run idempotent; already-current packages are skipped.
    $SUDO pacman -Sy --needed --noconfirm "${pkgs[@]}"
  fi
  ok "Pakete installiert."

  if [ "$PKG" = apt ]; then
    info "Hinweis: Debian-Binaernamen sind 'fdfind' (fd) und 'batcat' (bat)."
  fi
}

# --- guest agents -------------------------------------------------------------

# Enable a systemd unit only if systemd is present and the unit actually exists,
# so this stays quiet on non-systemd guests and when --no-desktop skipped vdagent.
enable_unit() {
  local unit="$1"
  if ! has systemctl; then
    warn "systemctl fehlt — '$unit' bitte manuell aktivieren."
    return 0
  fi
  if ! systemctl list-unit-files "$unit" >/dev/null 2>&1 \
       || ! systemctl list-unit-files "$unit" 2>/dev/null | grep -q "^$unit"; then
    warn "Unit '$unit' nicht gefunden — uebersprungen."
    return 0
  fi
  $SUDO systemctl enable --now "$unit"
  ok "Aktiviert: $unit"
}

enable_agents() {
  section "Gast-Agenten aktivieren"
  # qemu-guest-agent lets the host do clean shutdown/freeze; spice-vdagentd
  # gives clipboard sharing and automatic display resize.
  enable_unit "qemu-guest-agent.service"
  if [ "$WITH_DESKTOP" -eq 1 ]; then
    enable_unit "spice-vdagentd.service"
  else
    info "--no-desktop: spice-vdagentd uebersprungen."
  fi
}

# --- dotfiles -----------------------------------------------------------------

# Run the dotfiles' own install.sh inside a checkout/copy at $1. The dotfiles
# repo owns the symlink logic and backups; we just invoke it.
run_dotfiles_install() {
  local dir="$1"
  [ -d "$dir" ] || die "Dotfiles-Verzeichnis fehlt: $dir"
  if [ ! -x "$dir/install.sh" ] && [ ! -f "$dir/install.sh" ]; then
    die "Kein install.sh in $dir gefunden."
  fi
  info "Dotfiles installieren via $dir/install.sh"
  ( cd "$dir" && bash ./install.sh )
  ok "Dotfiles installiert."
}

provision_dotfiles() {
  section "Dotfiles einrichten"

  # Path beats URL: a virtiofs-mounted source avoids a network round trip and
  # works even on the isolated Kali network.
  if [ -n "$DOTFILES_PATH" ]; then
    [ -d "$DOTFILES_PATH" ] || die "Dotfiles-Pfad existiert nicht: $DOTFILES_PATH"
    # Copy out of the (possibly read-only) mount into the home dir, so the
    # install can write its bookkeeping and the dotfiles survive an unmount.
    local dest="$HOME/dotfiles"
    if [ -e "$dest" ]; then
      confirm "Ziel $dest existiert — ueberschreiben?" \
        || die "Abgebrochen (Dotfiles-Ziel existiert)."
      local backup; backup="$dest.bak.$(date +%Y%m%d-%H%M%S)"
      mv "$dest" "$backup"
      ok "Backup angelegt: $backup"
    fi
    info "Kopiere Dotfiles aus $DOTFILES_PATH nach $dest"
    cp -a "$DOTFILES_PATH" "$dest"
    run_dotfiles_install "$dest"
    return 0
  fi

  # Otherwise clone the git remote.
  need git
  local dest="$HOME/dotfiles"
  if [ -d "$dest/.git" ]; then
    info "Dotfiles-Klon existiert bereits in $dest — aktualisiere (git pull)."
    ( cd "$dest" && git pull --ff-only )
  else
    if [ -e "$dest" ]; then
      confirm "Ziel $dest existiert (kein git-Klon) — ueberschreiben?" \
        || die "Abgebrochen (Dotfiles-Ziel existiert)."
      local backup; backup="$dest.bak.$(date +%Y%m%d-%H%M%S)"
      mv "$dest" "$backup"
      ok "Backup angelegt: $backup"
    fi
    info "Klone Dotfiles von $DOTFILES_REPO nach $dest"
    git clone "$DOTFILES_REPO" "$dest"
  fi
  run_dotfiles_install "$dest"
}

# --- main ---------------------------------------------------------------------

main() {
  section "provision-guest — Gast einrichten"
  detect_pkg
  resolve_sudo
  info "Paketmanager: $PKG | Desktop: $([ "$WITH_DESKTOP" -eq 1 ] && echo ja || echo nein)"

  install_packages
  enable_agents
  provision_dotfiles

  section "Fertig"
  ok "Gast eingerichtet. Fuer Shell-Aenderungen neu anmelden oder 'exec bash'."
}

main
