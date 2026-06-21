#!/usr/bin/env bash
# install-cachyos.sh: define a CachyOS VM via virt-install.
# UEFI + swtpm TPM 2.0, virtio everywhere, virtio-gpu + virgl (3D over SPICE),
# the prebuilt NAT network (daily driver), optional virtiofs shared folder.
# Targets QEMU 10.0.8 / libvirt 11.3 on the Debian 13 host.
set -euo pipefail

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<'EOF'
install-cachyos.sh — CachyOS-VM per virt-install anlegen (UEFI + TPM 2.0, virtio, virgl, NAT)

Aufruf:
  ./scripts/install-cachyos.sh [--name cachyos] [--ram MB] [--cpus N] \
                               [--disk-size 60G] [--iso PATH] [--share HOSTDIR]

Optionen:
  --name NAME        Name der VM (Default: cachyos)
  --ram MB           Gast-RAM in MiB (Default: VM_RAM_MB aus config.env)
  --cpus N           Anzahl vCPUs (Default: VM_VCPUS aus config.env)
  --disk-size SIZE   Groesse der qcow2-Disk, z.B. 60G (Default: 60G)
  --iso PATH         Pfad zur CachyOS-ISO (Default: ISO_DIR/cachyos.iso)
  --share HOSTDIR    Host-Verzeichnis als virtiofs-Share in den Gast reichen
                     (Tag 'workspace'; braucht virtiofsd auf dem Host)
  -y, --yes          Rueckfragen ohne Nachfrage bestaetigen (ASSUME_YES=1)
  -h, --help         Diese Hilfe zeigen

CachyOS ist Arch-basiert und der Daily-Driver: NAT-Netz, UEFI mit emuliertem
TPM 2.0 und virtio-gpu+virgl fuer 3D ueber SPICE. Die Disk landet in VM_DIR.
Mehr Hintergrund: chapters/10-cachyos-vm.md und chapters/06-uefi-secureboot-tpm.md.
EOF
}

# Defaults. RAM/CPU fall back to the shared config values when not overridden.
NAME="cachyos"
RAM="$VM_RAM_MB"
CPUS="$VM_VCPUS"
DISK_SIZE="60G"
ISO=""
SHARE=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --name)      NAME="${2:?--name braucht einen Wert}"; shift 2 ;;
    --ram)       RAM="${2:?--ram braucht einen Wert}"; shift 2 ;;
    --cpus)      CPUS="${2:?--cpus braucht einen Wert}"; shift 2 ;;
    --disk-size) DISK_SIZE="${2:?--disk-size braucht einen Wert}"; shift 2 ;;
    --iso)       ISO="${2:?--iso braucht einen Wert}"; shift 2 ;;
    --share)     SHARE="${2:?--share braucht einen Wert}"; shift 2 ;;
    -y|--yes)    ASSUME_YES=1; shift ;;
    -h|--help)   usage; exit 0 ;;
    *)           usage; die "Unbekanntes Argument: $1" ;;
  esac
done

# confirm() in common.sh reads ASSUME_YES; export it so --yes takes effect there.
export ASSUME_YES="${ASSUME_YES:-0}"

need virt-install
need virsh

# CachyOS is rolling Arch; libvirt has no cachyos osinfo entry, so we map to
# the generic Arch profile. That only tunes guest-side defaults, nothing breaks.
OS_VARIANT="archlinux"

# Default ISO path lives next to the other media in ISO_DIR.
[ -n "$ISO" ] || ISO="$ISO_DIR/cachyos.iso"
[ -f "$ISO" ] || die "ISO nicht gefunden: $ISO (siehe scripts/download-isos.sh cachyos)"

# OVMF firmware must exist for the UEFI boot path.
[ -f "$OVMF_CODE" ] || die "OVMF-Firmware fehlt: $OVMF_CODE (Paket ovmf, siehe Kapitel 06)"

DISK_PATH="$VM_DIR/$NAME.qcow2"

# Refuse to clobber an existing domain or disk silently.
if virsh -c "$LIBVIRT_URI" dominfo "$NAME" >/dev/null 2>&1; then
  die "Domain '$NAME' existiert bereits. Erst entfernen: virsh -c $LIBVIRT_URI undefine --nvram --remove-all-storage $NAME"
fi
if [ -e "$DISK_PATH" ]; then
  die "Disk existiert bereits: $DISK_PATH (anderen --name waehlen oder Datei entfernen)"
fi

# Ensure the image directory exists so virt-install can create the qcow2.
[ -d "$VM_DIR" ] || die "VM-Verzeichnis fehlt: $VM_DIR (anlegen oder VM_DIR in config.env setzen)"

# The default NAT network must be active, otherwise the guest has no link.
if ! virsh -c "$LIBVIRT_URI" net-info "$NET_DEFAULT" >/dev/null 2>&1; then
  die "libvirt-Netz '$NET_DEFAULT' nicht gefunden. Pruefen: virsh -c $LIBVIRT_URI net-list --all"
fi
if ! virsh -c "$LIBVIRT_URI" net-list --name | grep -qx "$NET_DEFAULT"; then
  warn "Netz '$NET_DEFAULT' ist nicht aktiv. Starten: virsh -c $LIBVIRT_URI net-start $NET_DEFAULT"
fi

# virt-install arguments, built as an array so quoting stays intact.
ARGS=(
  --connect "$LIBVIRT_URI"
  --name "$NAME"
  --memory "$RAM"
  --vcpus "$CPUS"
  --cpu host-passthrough
  --machine q35
  --os-variant "$OS_VARIANT"
  --boot uefi
  --disk "path=$DISK_PATH,size=${DISK_SIZE%G},format=qcow2,bus=virtio"
  --network "network=$NET_DEFAULT,model=virtio"
  --tpm "backend.type=emulator,backend.version=2.0,model=tpm-crb"
  --graphics "spice,gl.enable=yes"
  --video virtio
  --channel spicevmc
  --sound none
  --rng /dev/urandom
  --cdrom "$ISO"
)

# Optional virtiofs share. virtiofs requires shared guest memory (memfd) and the
# virtiofsd helper on the host; warn instead of failing so the rest still works.
if [ -n "$SHARE" ]; then
  [ -d "$SHARE" ] || die "Share-Verzeichnis nicht gefunden: $SHARE"
  has virtiofsd || warn "virtiofsd ist nicht installiert: sudo apt install virtiofsd (Share wuerde sonst nicht starten)"
  ARGS+=(
    --memorybacking "access.mode=shared,source.type=memfd"
    --filesystem "$SHARE,workspace,driver.type=virtiofs"
  )
  info "virtiofs-Share: $SHARE -> Gast-Tag 'workspace' (im Gast mounten: mount -t virtiofs workspace /mnt)"
fi

section "CachyOS-VM anlegen"
info "Name:      $NAME"
info "RAM/CPUs:  ${RAM} MiB / ${CPUS} vCPUs"
info "Disk:      $DISK_PATH (${DISK_SIZE})"
info "ISO:       $ISO"
info "Netz:      $NET_DEFAULT (NAT)"
info "Firmware:  UEFI ($OVMF_CODE) + emuliertes TPM 2.0"
[ -n "$SHARE" ] && info "Share:     $SHARE (virtiofs)"

confirm "VM '$NAME' jetzt per virt-install anlegen?" || die "Abgebrochen."

# virt-install creates the qcow2, defines the domain, writes a per-VM NVRAM copy
# from the OVMF vars template and opens the SPICE console (virt-viewer).
virt-install "${ARGS[@]}"

ok "VM '$NAME' angelegt. Konsole erneut oeffnen: virt-viewer -c $LIBVIRT_URI $NAME"
info "Status:  virsh -c $LIBVIRT_URI list --all"
info "Snapshot vor dem ersten Update: ./scripts/snapshot.sh create $NAME clean"
