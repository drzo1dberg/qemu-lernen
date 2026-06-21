#!/usr/bin/env bash
# run-vm.sh: boot an already installed disk image with raw qemu-system-x86_64.
# This is the teaching runner for daily use after install: it shows the same
# explicit flags the chapters explain (KVM, q35, virtio, SPICE/GTK, UEFI),
# rather than hiding them behind libvirt. For permanent operation prefer the
# libvirt path (see chapter 07). Tuned for QEMU 10.0.8 on this Debian 13 host.
set -euo pipefail

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<'EOF'
Aufruf: run-vm.sh DISK [Optionen]

Bootet eine installierte Disk mit rohem qemu-system-x86_64 und guten
virtio/SPICE/UEFI-Defaults. Das ist der Lern-Runner fuer den Alltag nach der
Installation; fuer Dauerbetrieb siehe libvirt (Kapitel 07).

Argumente:
  DISK                  Pfad zur installierten Disk (qcow2 oder raw).
                        Relative Namen werden in VM_DIR gesucht.

Optionen:
  --ram MB              Gast-RAM in MB (Default: VM_RAM_MB).
  --cpus N              vCPUs (Default: VM_VCPUS).
  --uefi                Per UEFI/OVMF booten statt SeaBIOS. Legt eine pro-VM
                        beschreibbare VARS-Kopie in VM_DIR an, falls noch nicht da.
  --display gtk|spice   Anzeige: GTK-Fenster (Default) oder SPICE (spice-app
                        startet lokal remote-viewer, bietet Clipboard/USB).
  --net user|none       Netz: user-mode/slirp mit virtio-net (Default) oder
                        kein Netz (none).
  -y, --yes             Nicht nachfragen (ASSUME_YES=1), fuer non-interaktiv.
  -h, --help            Diese Hilfe.

Beispiele:
  run-vm.sh cachyos.qcow2 --uefi --display spice
  run-vm.sh /storage/vms/kali.qcow2 --ram 4096 --cpus 4 --net none
EOF
}

main() {
  local disk="" ram="$VM_RAM_MB" cpus="$VM_VCPUS"
  local uefi=0 display="gtk" net="user"

  while [ $# -gt 0 ]; do
    case "$1" in
      --ram)
        [ $# -ge 2 ] || die "Option --ram braucht ein Argument (MB)."
        ram="$2"; shift 2 ;;
      --cpus)
        [ $# -ge 2 ] || die "Option --cpus braucht ein Argument (N)."
        cpus="$2"; shift 2 ;;
      --uefi)
        uefi=1; shift ;;
      --display)
        [ $# -ge 2 ] || die "Option --display braucht ein Argument (gtk|spice)."
        display="$2"; shift 2 ;;
      --net)
        [ $# -ge 2 ] || die "Option --net braucht ein Argument (user|none)."
        net="$2"; shift 2 ;;
      -y|--yes)
        # Consumed by confirm() from common.sh, hence the disable.
        # shellcheck disable=SC2034
        ASSUME_YES=1; shift ;;
      -h|--help)
        usage; exit 0 ;;
      --)
        shift; break ;;
      -*)
        usage; die "Unbekannte Option: $1" ;;
      *)
        [ -z "$disk" ] || die "Mehr als ein DISK-Argument: $1"
        disk="$1"; shift ;;
    esac
  done

  # Trailing positional args after a literal "--".
  while [ $# -gt 0 ]; do
    [ -z "$disk" ] || die "Mehr als ein DISK-Argument: $1"
    disk="$1"; shift
  done

  [ -n "$disk" ] || { usage; die "Kein DISK angegeben."; }

  case "$display" in
    gtk|spice) ;;
    *) die "Ungueltiger Wert fuer --display: $display (erlaubt: gtk|spice)." ;;
  esac
  case "$net" in
    user|none) ;;
    *) die "Ungueltiger Wert fuer --net: $net (erlaubt: user|none)." ;;
  esac
  [[ "$ram" =~ ^[0-9]+$ ]] || die "Ungueltiger Wert fuer --ram: $ram (Zahl in MB erwartet)."
  [[ "$cpus" =~ ^[0-9]+$ ]] || die "Ungueltiger Wert fuer --cpus: $cpus (ganze Zahl erwartet)."

  need qemu-system-x86_64

  # Resolve a bare name against VM_DIR so "cachyos.qcow2" just works.
  if [ ! -e "$disk" ] && [ "${disk#/}" = "$disk" ] && [ "${disk#./}" = "$disk" ]; then
    disk="$VM_DIR/$disk"
  fi
  [ -f "$disk" ] || die "Disk nicht gefunden: $disk (erst mit make-disk.sh anlegen, dann via run-iso.sh installieren)."

  # qemu wants the on-disk format explicitly; never let it probe (raw vs qcow2
  # auto-detection on a CoW image is a known foot-gun). Trust the extension.
  local fmt="qcow2"
  case "$disk" in
    *.raw|*.img) fmt="raw" ;;
  esac

  # Base machine: KVM acceleration, modern q35 chipset, host CPU passthrough.
  # On first run "info" reminds the learner that KVM provides the speedup.
  local -a qemu=(
    qemu-system-x86_64
    -enable-kvm
    -machine q35
    -cpu host
    -smp "$cpus"
    -m "$ram"
  )

  # Paravirtualised disk: far faster than emulated IDE/SATA, the virtio path
  # the chapters teach.
  qemu+=(-drive "file=$disk,if=virtio,format=$fmt")

  # Useful paravirtual devices: balloon for flexible RAM, a virtio RNG fed from
  # the host so the guest's entropy pool fills quickly.
  qemu+=(
    -device virtio-balloon
    -object "rng-random,filename=/dev/urandom,id=rng0"
    -device "virtio-rng-pci,rng=rng0"
  )

  # Networking. user-mode/slirp needs no root and no bridge; "none" leaves the
  # guest offline on purpose (e.g. an isolated Kali session).
  case "$net" in
    user) qemu+=(-nic "user,model=virtio-net-pci") ;;
    none) qemu+=(-nic none) ;;
  esac

  # Graphics. Both paths use virtio-vga-gl for 3D via virgl (OpenGL); this host
  # has a single NVIDIA GPU, so virgl is the answer, not GPU passthrough.
  case "$display" in
    gtk)   qemu+=(-display "gtk,gl=on" -device virtio-vga-gl) ;;
    spice) qemu+=(-display "spice-app,gl=on" -device virtio-vga-gl) ;;
  esac

  # UEFI/OVMF as a pflash pair: CODE is read-only and shared, VARS is a
  # per-VM writable copy of the template so each guest keeps its own boot vars.
  if [ "$uefi" = 1 ]; then
    [ -f "$OVMF_CODE" ] || die "OVMF CODE fehlt: $OVMF_CODE (Paket ovmf, siehe Kapitel 01)."
    [ -f "$OVMF_VARS_TEMPLATE" ] || die "OVMF VARS-Vorlage fehlt: $OVMF_VARS_TEMPLATE (Paket ovmf)."

    local vars="${disk%.*}_VARS.fd"
    if [ ! -f "$vars" ]; then
      info "Lege pro-VM OVMF-VARS-Kopie an: $vars"
      mkdir -p "$(dirname "$vars")"
      cp "$OVMF_VARS_TEMPLATE" "$vars"
      ok "VARS-Kopie erstellt."
    fi

    qemu+=(
      -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
      -drive "if=pflash,format=raw,file=$vars"
    )
  fi

  info "Starte VM von $disk (RAM ${ram} MB, ${cpus} vCPUs, Display ${display}, Netz ${net}, UEFI $([ "$uefi" = 1 ] && echo an || echo aus))."
  info "KVM liefert die Beschleunigung; Maus-Grab loest Strg+Alt+G, QEMU-Monitor Strg+Alt+2."

  # Booting an installed disk is non-destructive, but a wrong image (e.g. one
  # still being installed elsewhere) can corrupt it, so confirm once.
  confirm "VM jetzt starten?" || die "Abgebrochen."

  exec "${qemu[@]}"
}

main "$@"
