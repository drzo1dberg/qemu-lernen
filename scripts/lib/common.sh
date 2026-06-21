# common.sh: shared helpers for the qemu-lernen scripts.
# Sourced, never executed. Provides logging, prompts, capability checks
# and central configuration with overridable defaults. The contract every
# other script relies on, so keep it backwards compatible.
# shellcheck shell=bash

# Resolve the repo root from this file's location (scripts/lib/common.sh).
QL_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QL_REPO_DIR="$(cd "$QL_LIB_DIR/../.." && pwd)"

# Colours, but only when stderr is a real terminal.
if [ -t 2 ]; then
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YLW=$'\033[33m'
  C_BLU=$'\033[34m'; C_DIM=$'\033[2m';  C_RST=$'\033[0m'
else
  C_RED=; C_GRN=; C_YLW=; C_BLU=; C_DIM=; C_RST=
fi

# Logging goes to stderr so a script's real output (a path, a value) stays
# clean on stdout and stays pipeable. User-facing text is German on purpose,
# matching the dotfiles repo; code comments stay English.
log()     { printf '%s\n' "$*" >&2; }
info()    { printf '%s%s%s\n' "$C_BLU" "$*" "$C_RST" >&2; }
ok()      { printf '%s\xe2\x9c\x93 %s%s\n' "$C_GRN" "$*" "$C_RST" >&2; }
warn()    { printf '%sWARNUNG:%s %s\n' "$C_YLW" "$C_RST" "$*" >&2; }
err()     { printf '%sFEHLER:%s %s\n' "$C_RED" "$C_RST" "$*" >&2; }
die()     { err "$*"; exit 1; }
section() { printf '\n%s== %s ==%s\n' "$C_DIM" "$*" "$C_RST" >&2; }

# Capability checks.
has()  { command -v "$1" >/dev/null 2>&1; }
need() { has "$1" || die "Benoetigtes Programm fehlt: $1 (siehe Kapitel 01 / scripts/00-preflight.sh)"; }

# Yes/no prompt. ASSUME_YES=1 (or a --yes flag the caller maps to it) skips it,
# so the scripts stay usable non-interactively without ever defaulting to yes.
confirm() {
  local prompt="${1:-Fortfahren?}"
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  printf '%s [j/N] ' "$prompt" >&2
  local ans; read -r ans
  case "$ans" in [jJyY]*) return 0 ;; *) return 1 ;; esac
}

# Central configuration. Load the user's config.env if it exists, then fill in
# every value the user did not set. An explicit environment variable always
# wins because := only assigns when unset or empty.
# shellcheck source=/dev/null
[ -f "$QL_REPO_DIR/config.env" ] && . "$QL_REPO_DIR/config.env"

: "${VM_DIR:=/storage/vms}"            # disk images live on the big btrfs disk
: "${ISO_DIR:=$VM_DIR/iso}"            # downloaded and verified install media
: "${VM_RAM_MB:=4096}"                 # default guest RAM (host has only 15 GiB)
: "${VM_VCPUS:=4}"                     # default guest vCPUs (host has 16 cores)
: "${LIBVIRT_URI:=qemu:///system}"     # system libvirt, not the per-user session
: "${NET_DEFAULT:=default}"            # the prebuilt libvirt NAT network
: "${NET_ISOLATED:=isolated}"          # name of the isolated network for Kali
: "${DOTFILES_URL:=https://github.com/drzo1dberg/dotfiles.git}"
# OVMF (UEFI firmware) paths as shipped by Debian 13 / trixie's ovmf package.
: "${OVMF_CODE:=/usr/share/OVMF/OVMF_CODE_4M.fd}"
: "${OVMF_VARS_TEMPLATE:=/usr/share/OVMF/OVMF_VARS_4M.fd}"

export QL_REPO_DIR VM_DIR ISO_DIR VM_RAM_MB VM_VCPUS LIBVIRT_URI \
       NET_DEFAULT NET_ISOLATED DOTFILES_URL OVMF_CODE OVMF_VARS_TEMPLATE
