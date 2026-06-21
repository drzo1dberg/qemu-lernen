#!/usr/bin/env bash
# install-kali.sh: define a persistent Kali VM via virt-install.
# Opinionated, safety-first recipe: UEFI, virtio everywhere, SPICE + virtio-gpu,
# and — by default — an ISOLATED libvirt network (forward mode none) so an
# offensive distro cannot touch the host LAN unless you explicitly choose NAT.
set -euo pipefail

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<EOF
install-kali.sh — Kali-VM per virt-install anlegen (UEFI, virtio, SPICE).

Aufruf:
  ./scripts/install-kali.sh [Optionen]

Optionen:
  --name NAME        Name der VM (Default: kali)
  --ram MB           Arbeitsspeicher in MiB (Default: $VM_RAM_MB)
  --cpus N           Anzahl vCPUs (Default: $VM_VCPUS)
  --disk-size SIZE   Groesse der qcow2-Disk, z.B. 40G (Default: 40G)
  --net MODE         Netz: isolated (Default, abgeschottet) oder default (NAT)
  --iso PATH         Pfad zur Kali-ISO (Default: \$ISO_DIR/kali.iso)
  -y, --yes          Nicht nachfragen (setzt ASSUME_YES=1)
  -h, --help         Diese Hilfe

Sicherheits-Default: Kali laeuft im ISOLIERTEN Netz ('$NET_ISOLATED', forward none).
Fuer Updates kurz '--net default' (NAT) nutzen und danach wieder isoliert booten.
Die Disk liegt in \$VM_DIR ($VM_DIR), ISOs in \$ISO_DIR ($ISO_DIR).
EOF
}

# Defaults; --ram/--cpus fall back to the library's central config.
name="kali"
ram="$VM_RAM_MB"
cpus="$VM_VCPUS"
disk_size="40G"
net="isolated"
iso="$ISO_DIR/kali.iso"

while [ $# -gt 0 ]; do
  case "$1" in
    --name)      name="${2:?--name braucht ein Argument}"; shift 2 ;;
    --ram)       ram="${2:?--ram braucht ein Argument}"; shift 2 ;;
    --cpus)      cpus="${2:?--cpus braucht ein Argument}"; shift 2 ;;
    --disk-size) disk_size="${2:?--disk-size braucht ein Argument}"; shift 2 ;;
    --net)       net="${2:?--net braucht ein Argument}"; shift 2 ;;
    --iso)       iso="${2:?--iso braucht ein Argument}"; shift 2 ;;
    -y|--yes)    export ASSUME_YES=1; shift ;;  # consumed by confirm() in common.sh
    -h|--help)   usage; exit 0 ;;
    *)           usage; die "Unbekannte Option: $1" ;;
  esac
done

# Validate the network choice early so a typo fails before we touch anything.
case "$net" in
  isolated) network_name="$NET_ISOLATED" ;;
  default)  network_name="$NET_DEFAULT" ;;
  *)        usage; die "--net erwartet 'isolated' oder 'default', nicht: $net" ;;
esac

# virt-install drives libvirt; virsh is used for the existence/network checks.
need virt-install
need virsh

section "Kali-VM anlegen"

[ -r "$iso" ] || die "ISO nicht gefunden oder nicht lesbar: $iso (siehe scripts/download-isos.sh kali)"

# Refuse to silently clobber an existing domain of the same name.
if virsh -c "$LIBVIRT_URI" dominfo "$name" >/dev/null 2>&1; then
  die "Eine Domain namens '$name' existiert bereits. Erst entfernen: virsh -c $LIBVIRT_URI undefine --nvram --remove-all-storage $name"
fi

disk_path="$VM_DIR/$name.qcow2"

# Make sure the target directory exists before virt-install writes the qcow2.
# On the btrfs VM disk the chattr +C against double-CoW is make-disk.sh's job;
# here we only ensure the path is usable.
[ -d "$VM_DIR" ] || die "VM-Verzeichnis fehlt: $VM_DIR (anlegen lassen oder config.env pruefen)"

# The chosen network must exist and be active, otherwise virt-install fails late
# with a cryptic error. Check up front and point at net-isolated.sh for Kali.
if ! virsh -c "$LIBVIRT_URI" net-info "$network_name" >/dev/null 2>&1; then
  if [ "$net" = isolated ]; then
    die "Isoliertes Netz '$network_name' fehlt. Erst anlegen: ./scripts/net-isolated.sh create"
  fi
  die "Netz '$network_name' ist libvirt nicht bekannt. Verfuegbare Netze: virsh -c $LIBVIRT_URI net-list --all"
fi
if ! virsh -c "$LIBVIRT_URI" net-info "$network_name" 2>/dev/null | grep -qi '^Active:.*yes'; then
  if [ "$net" = isolated ]; then
    die "Isoliertes Netz '$network_name' ist nicht aktiv. Starten: ./scripts/net-isolated.sh start"
  fi
  die "Netz '$network_name' ist nicht aktiv. Starten: virsh -c $LIBVIRT_URI net-start $network_name"
fi

# Kali has no dedicated libosinfo entry, and osinfo-query (package libosinfo-bin)
# is not installed on this host. So instead of guessing an id, let virt-install
# detect the OS straight from the install media. require=off downgrades an
# unknown OS to a warning instead of aborting — Kali is Debian-derived, so the
# detection lands on a usable guest profile either way. If a future libosinfo
# ever ships a real kali entry, override the --osinfo value below.
osinfo_arg="detect=on,require=off"

if [ "$net" = isolated ]; then
  info "Netz: ISOLIERT ('$network_name', forward none) — Kali ist vom Host-LAN abgeschottet."
else
  warn "Netz: NAT ('$network_name'). Kali hat Internet- und LAN-Routen. Nur fuer Updates, danach wieder isoliert booten."
fi
info "osinfo: $osinfo_arg (Auto-Erkennung vom Installationsmedium)"

log ""
log "Geplante VM:"
log "  Name:       $name"
log "  RAM:        ${ram} MiB"
log "  vCPUs:      $cpus"
log "  Disk:       $disk_path (${disk_size}, qcow2, virtio)"
log "  Netz:       $network_name ($net)"
log "  ISO:        $iso"
log "  Firmware:   UEFI (OVMF), SPICE + virtio-gpu"
log ""

# virt-install registers a persistent domain and creates the qcow2 disk —
# treat it as destructive and confirm first (--yes / ASSUME_YES skips).
confirm "VM '$name' jetzt mit virt-install anlegen?" || die "Abgebrochen."

# Flags target QEMU 10.0.8 / libvirt 11.3 on this Debian 13 host:
#   --boot uefi          libvirt picks the OVMF firmware descriptor and gives
#                        the domain its own writable NVRAM copy automatically.
#   --cpu host-passthrough  expose the AMD host CPU 1:1 (best perf, enables KVM).
#   --machine q35        modern PCIe chipset, required for sane UEFI/virtio.
#   --disk bus=virtio    paravirtualised block device (fast, no emulation).
#   --network model=virtio  paravirtualised NIC on the chosen network.
#   --graphics spice,gl.enable=yes + --video virtio  virtio-gpu with virgl 3D
#                        over SPICE (this host has a single NVIDIA GPU → virgl,
#                        not passthrough).
#   --channel spicevmc   guest agent channel for clipboard / auto-resize.
#   --sound none         no emulated audio device for a tooling VM.
#   --cdrom              boot the installer ISO.
virt-install \
  --connect "$LIBVIRT_URI" \
  --name "$name" \
  --osinfo "$osinfo_arg" \
  --memory "$ram" \
  --vcpus "$cpus" \
  --cpu host-passthrough \
  --machine q35 \
  --boot uefi \
  --disk "path=$disk_path,size=${disk_size%G},format=qcow2,bus=virtio" \
  --network "network=$network_name,model=virtio" \
  --graphics spice,gl.enable=yes \
  --video virtio \
  --channel spicevmc \
  --sound none \
  --cdrom "$iso"

ok "VM '$name' angelegt. Konsole: virt-viewer -c $LIBVIRT_URI $name (oder virt-manager)."
if [ "$net" = isolated ]; then
  info "Nach der Installation: Snapshot 'clean' anlegen — ./scripts/snapshot.sh create $name clean"
fi
