#!/usr/bin/env bash
# run-iso.sh: boot an install/live ISO with the raw qemu-system-x86_64 CLI.
# This is the learning runner from chapter 02 -- it assembles exactly the flags
# the chapter teaches (KVM, q35, virtio, SPICE/GTK, optional UEFI) and prints,
# via info, which ones it sets and why. libvirt does this for you later; here you
# see the building blocks.
set -euo pipefail

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<'EOF'
Aufruf: run-iso.sh ISO [Optionen]

Bootet ein ISO live mit roher qemu-system-x86_64 (Lern-Runner, Kapitel 02).

Argumente:
  ISO                Pfad zum Boot-/Live-ISO (Pflicht).

Optionen:
  --disk DISK        qcow2-Disk zusaetzlich anhaengen (z.B. zum Installieren).
  --ram MB           Gast-RAM in MiB (Default: VM_RAM_MB).
  --cpus N           Anzahl vCPUs (Default: VM_VCPUS).
  --uefi             Mit OVMF/UEFI statt SeaBIOS booten.
  --display gtk|spice  Anzeige: lokales GTK-Fenster oder SPICE (Default: gtk).
  -y, --yes          Rueckfragen automatisch bestaetigen (nicht-interaktiv).
  -h, --help         Diese Hilfe anzeigen.

Beispiele:
  run-iso.sh /storage/vms/iso/kali-live.iso
  run-iso.sh /storage/vms/iso/cachyos.iso --uefi --cpus 6 --display spice
  run-iso.sh /storage/vms/iso/cachyos.iso --disk /storage/vms/cachyos.qcow2 --uefi
EOF
}

main() {
  local iso="" disk="" ram="$VM_RAM_MB" cpus="$VM_VCPUS" uefi=0 display="gtk"

  while [ $# -gt 0 ]; do
    case "$1" in
      --disk)    disk="${2:-}"; [ -n "$disk" ] || die "--disk braucht einen Pfad."; shift 2 ;;
      --ram)     ram="${2:-}";  [ -n "$ram" ]  || die "--ram braucht einen Wert in MiB."; shift 2 ;;
      --cpus)    cpus="${2:-}"; [ -n "$cpus" ] || die "--cpus braucht eine Anzahl."; shift 2 ;;
      --uefi)    uefi=1; shift ;;
      --display) display="${2:-}"; [ -n "$display" ] || die "--display braucht gtk oder spice."; shift 2 ;;
      -y|--yes)  ASSUME_YES=1; export ASSUME_YES; shift ;;  # consumed by confirm() in common.sh
      -h|--help) usage; exit 0 ;;
      --)        shift; break ;;
      -*)        usage; die "Unbekannte Option: $1" ;;
      *)
        [ -z "$iso" ] || die "Mehr als ein ISO angegeben: $1"
        iso="$1"; shift ;;
    esac
  done

  [ -n "$iso" ] || { usage; die "Kein ISO angegeben."; }
  [ -f "$iso" ] || die "ISO nicht gefunden: $iso"

  case "$ram"  in *[!0-9]*) die "--ram erwartet eine Zahl (MiB), bekam: $ram" ;; esac
  case "$cpus" in *[!0-9]*) die "--cpus erwartet eine Zahl, bekam: $cpus" ;; esac
  [ "$ram"  -gt 0 ] || die "--ram muss groesser als 0 sein."
  [ "$cpus" -gt 0 ] || die "--cpus muss groesser als 0 sein."

  case "$display" in
    gtk|spice) ;;
    *) die "--display erwartet gtk oder spice, bekam: $display" ;;
  esac

  need qemu-system-x86_64

  # KVM is what turns the emulator into a virtualiser; without /dev/kvm the run
  # falls back to pure software emulation (10-100x slower). Warn instead of
  # failing -- a curious user may still want to watch a slow emulated boot.
  if [ -w /dev/kvm ]; then
    info "KVM aktiv: die Beschleunigung kommt vom Kernel-Modul (AMD-V/svm). Erst damit wird aus dem Emulator ein Virtualisierer."
  else
    warn "/dev/kvm nicht beschreibbar -- ohne KVM laeuft alles emuliert und sehr langsam. Siehe Kapitel 01 / scripts/00-preflight.sh."
    confirm "Trotzdem ohne KVM-Beschleunigung starten?" || die "Abgebrochen."
  fi

  section "QEMU-Aufruf wird zusammengesetzt"

  # Build the argv as an array so paths with spaces survive and quoting stays
  # honest. Each block mirrors a section of chapter 02.
  local -a args=(
    -enable-kvm
    -machine q35
    -cpu host
    -smp "$cpus"
    -m "$ram"
  )
  info "Maschine q35, CPU host, ${cpus} vCPUs, ${ram} MiB RAM."

  # ISO as a virtual CD-ROM, booting from it ('d' = CD-ROM drive).
  args+=(-cdrom "$iso" -boot d)
  info "ISO als CD-ROM eingehaengt, Boot-Reihenfolge auf CD (-boot d)."

  # Optional install target as a paravirtualised virtio disk.
  if [ -n "$disk" ]; then
    [ -f "$disk" ] || die "Disk nicht gefunden: $disk (mit scripts/make-disk.sh erzeugen)."
    args+=(-drive "file=$disk,if=virtio,format=qcow2")
    info "Disk angehaengt (virtio, qcow2): $disk"
  fi

  # User-mode networking (slirp): internet access without host configuration,
  # enough for a live test. Isolation/NAT topics live in chapter 04.
  args+=(-nic "user,model=virtio-net-pci")
  info "Netz: user-mode (slirp) ueber virtio-net-pci."

  # Display + paravirtualised GPU with the OpenGL/virgl path. On this host (one
  # NVIDIA GPU) virgl is the right choice; passthrough would steal the desktop.
  case "$display" in
    gtk)
      args+=(-display "gtk,gl=on" -device virtio-vga-gl)
      info "Anzeige: GTK-Fenster mit OpenGL (virtio-vga-gl, virgl-3D)."
      ;;
    spice)
      args+=(-display "spice-app,gl=on" -device virtio-vga-gl)
      info "Anzeige: SPICE (spice-app startet lokal remote-viewer; Clipboard/USB-Komfort)."
      ;;
  esac

  # Optional UEFI via the OVMF pflash pair. CODE is read-only and shared; VARS
  # must be a per-VM writable copy, so we derive a stable name from the ISO and
  # seed it from the template once. See chapter 06 for why the split matters.
  if [ "$uefi" -eq 1 ]; then
    [ -f "$OVMF_CODE" ] || die "OVMF-Code fehlt: $OVMF_CODE (Paket ovmf, siehe Kapitel 06)."
    [ -f "$OVMF_VARS_TEMPLATE" ] || die "OVMF-Vars-Vorlage fehlt: $OVMF_VARS_TEMPLATE (Paket ovmf)."

    local iso_base vars
    iso_base="$(basename "$iso")"
    vars="$VM_DIR/${iso_base%.*}-OVMF_VARS.fd"

    if [ ! -f "$vars" ]; then
      [ -d "$VM_DIR" ] || die "VM_DIR existiert nicht: $VM_DIR (siehe config.env)."
      cp "$OVMF_VARS_TEMPLATE" "$vars"
      ok "UEFI-Variablenkopie angelegt: $vars"
    else
      info "UEFI-Variablenkopie bereits vorhanden: $vars"
    fi

    args+=(
      -drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE"
      -drive "if=pflash,format=raw,file=$vars"
    )
    info "UEFI aktiv: OVMF-Code (read-only) + pro-VM beschreibbare Variablen."
  else
    info "Firmware: SeaBIOS (Default). Fuer UEFI --uefi setzen."
  fi

  # Quality-of-life devices both VMs benefit from: a balloon for reclaimable
  # guest memory and a virtio RNG so the guest never starves for entropy.
  args+=(
    -device virtio-balloon
    -object "rng-random,filename=/dev/urandom,id=rng0"
    -device "virtio-rng-pci,rng=rng0"
  )
  info "Zusatz: virtio-balloon und virtio-rng (Entropie aus /dev/urandom)."

  log ""
  log "qemu-system-x86_64 ${args[*]}"
  log ""
  info "Maus-Grab loesen: Strg+Alt+G. QEMU-Monitor: Strg+Alt+2 (zurueck: Strg+Alt+1)."

  exec qemu-system-x86_64 "${args[@]}"
}

main "$@"
