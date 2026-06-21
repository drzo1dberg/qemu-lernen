#!/usr/bin/env bash
# 00-preflight.sh: read-only host check for the qemu-lernen setup.
# Inspect only, never change anything. set -u but no -e: every check has to
# run even if an earlier one failed, exactly like the runbook's inspect.sh.
set -u

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

# Collected warnings. We print them again in the summary so the whole picture
# shows up in one place at the end of the run.
WARNINGS=()
note_warn() { warn "$1"; WARNINGS+=("$1"); }

usage() {
  cat >&2 <<'EOF'
Aufruf: ./scripts/00-preflight.sh [-y|--yes] [-h|--help]

READ-ONLY Host-Check fuer QEMU/KVM/libvirt. Aendert nichts, sammelt nur
Warnungen und gibt am Ende eine Zusammenfassung aus.

Optionen:
  -y, --yes    Annahmen ohne Rueckfrage (fuer nicht-interaktive Laeufe).
  -h, --help   Diese Hilfe anzeigen.
EOF
}

# Argument parsing. The script is read-only, so --yes only matters if a future
# check ever needs confirm(); we still honour it for a uniform CLI.
# ASSUME_YES is consumed by confirm() in common.sh, not read locally.
# shellcheck disable=SC2034
while [ "$#" -gt 0 ]; do
  case "$1" in
    -y|--yes) ASSUME_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    *) err "Unbekannte Option: $1"; usage; exit 2 ;;
  esac
  shift
done

# --- CPU virtualization -----------------------------------------------------
section "CPU-Virtualisierung"
if grep -Eq '\b(svm|vmx)\b' /proc/cpuinfo; then
  if grep -q '\bsvm\b' /proc/cpuinfo; then
    ok "Hardware-Virtualisierung aktiv (AMD-V / svm)."
  else
    ok "Hardware-Virtualisierung aktiv (Intel VT-x / vmx)."
  fi
else
  note_warn "Keine CPU-Virtualisierung (svm/vmx) in /proc/cpuinfo gefunden. Ist sie im BIOS/UEFI aktiviert?"
fi

# --- /dev/kvm ---------------------------------------------------------------
section "/dev/kvm"
if [ -e /dev/kvm ]; then
  if [ -w /dev/kvm ] && [ -r /dev/kvm ]; then
    ok "/dev/kvm vorhanden und beschreibbar."
  else
    note_warn "/dev/kvm vorhanden, aber nicht les-/schreibbar fuer dich. Gruppe kvm fehlt vermutlich (siehe unten)."
  fi
else
  note_warn "/dev/kvm fehlt. Ist das kvm-Modul geladen (kvm_amd) und Virtualisierung im BIOS an?"
fi

# --- group membership -------------------------------------------------------
section "Gruppen-Mitgliedschaft"
# id -nG lists the effective groups of the current login session. New group
# memberships only take effect after a relogin, so this is the honest check.
# Read into an array so we can match exact names without word-splitting tricks.
read -r -a groups_now < <(id -nG 2>/dev/null)
in_group() {
  local want="$1" g
  for g in "${groups_now[@]}"; do
    [ "$g" = "$want" ] && return 0
  done
  return 1
}
for grp in kvm libvirt; do
  if in_group "$grp"; then
    ok "In Gruppe '$grp'."
  else
    note_warn "Nicht in Gruppe '$grp'. Per 'sudo usermod -aG $grp \"\$USER\"' nachtragen, dann neu anmelden."
  fi
done

# --- packages ---------------------------------------------------------------
section "Pakete (dpkg)"
# Returns 0 if the package is installed (state "ii"), 1 otherwise.
pkg_installed() {
  dpkg-query -W -f='${db:Status-Status}\n' "$1" 2>/dev/null | grep -qx 'installed'
}
check_pkg() {
  local pkg="$1"
  if pkg_installed "$pkg"; then
    ok "$pkg installiert."
  else
    note_warn "Paket fehlt: $pkg (siehe Kapitel 01). Per 'sudo apt install $pkg' nachinstallieren."
  fi
}
if has dpkg-query; then
  for pkg in qemu-system-x86 qemu-utils libvirt-daemon-system virtinst \
             virt-viewer ovmf swtpm swtpm-tools spice-client-gtk; do
    check_pkg "$pkg"
  done
  # virtiofsd is optional: only needed for virtiofs shared folders (Kapitel 10).
  if pkg_installed virtiofsd; then
    ok "virtiofsd installiert (Shared Folders moeglich)."
  else
    info "virtiofsd nicht installiert (optional, nur fuer virtiofs-Shared-Folder noetig: 'sudo apt install virtiofsd')."
  fi
else
  note_warn "dpkg-query nicht gefunden; Paket-Pruefung uebersprungen (kein Debian-System?)."
fi

# --- libvirt daemon ---------------------------------------------------------
section "libvirt-Dienst"
# Debian 13 may run either the monolithic libvirtd or the modular virtqemud;
# either one being active is fine.
if has systemctl; then
  if systemctl is-active --quiet libvirtd; then
    ok "Dienst libvirtd ist aktiv."
  elif systemctl is-active --quiet virtqemud; then
    ok "Dienst virtqemud ist aktiv (modulares libvirt)."
  else
    note_warn "Weder libvirtd noch virtqemud aktiv. Per 'sudo systemctl enable --now libvirtd' starten."
  fi
else
  note_warn "systemctl nicht gefunden; libvirt-Dienststatus nicht pruefbar."
fi

# --- default libvirt network -----------------------------------------------
section "libvirt-Netz '$NET_DEFAULT'"
if has virsh; then
  # net-list without --all shows only active networks; that is what we want.
  if virsh -c "$LIBVIRT_URI" net-list 2>/dev/null | awk 'NR>2 {print $1}' | grep -qx "$NET_DEFAULT"; then
    ok "Netz '$NET_DEFAULT' ist aktiv."
  elif virsh -c "$LIBVIRT_URI" net-list --all 2>/dev/null | awk 'NR>2 {print $1}' | grep -qx "$NET_DEFAULT"; then
    note_warn "Netz '$NET_DEFAULT' ist definiert, aber inaktiv. Per 'virsh -c $LIBVIRT_URI net-start $NET_DEFAULT' starten."
  else
    note_warn "Netz '$NET_DEFAULT' nicht gefunden. Per 'virsh -c $LIBVIRT_URI net-list --all' pruefen."
  fi
else
  note_warn "virsh nicht gefunden; libvirt-Netz nicht pruefbar (Paket virtinst/libvirt-clients fehlt?)."
fi

# --- free RAM ---------------------------------------------------------------
section "Arbeitsspeicher"
if has free; then
  # free -m: total in field 2, available in field 7 of the "Mem:" line.
  read -r mem_total mem_avail < <(free -m | awk '/^Mem:/ {print $2, $7}')
  log "Gesamt: ${mem_total} MiB, verfuegbar: ${mem_avail} MiB. Default pro VM: ${VM_RAM_MB} MiB."
  if [ "${mem_avail:-0}" -lt "$VM_RAM_MB" ]; then
    note_warn "Verfuegbarer RAM (${mem_avail} MiB) liegt unter dem VM-Default (${VM_RAM_MB} MiB). VM kleiner dimensionieren."
  else
    ok "Genug RAM fuer eine VM mit ${VM_RAM_MB} MiB frei."
  fi
  # The host has only ~15 GiB; running two big guests at once is tight.
  if [ "${mem_total:-0}" -lt 16000 ]; then
    info "Host-RAM ist knapp (~15 GiB). Nicht zwei grosse VMs gleichzeitig betreiben."
  fi
else
  note_warn "'free' nicht gefunden; RAM nicht pruefbar."
fi

# --- free disk space in VM_DIR ----------------------------------------------
section "Plattenplatz in VM_DIR ($VM_DIR)"
if [ -d "$VM_DIR" ]; then
  # df on the directory itself reports the filesystem that actually holds it.
  read -r vm_fstype vm_avail < <(df -PT "$VM_DIR" | awk 'NR==2 {print $2, $5}')
  vm_avail_h="$(df -Ph "$VM_DIR" | awk 'NR==2 {print $4}')"
  log "Dateisystem: ${vm_fstype}, frei: ${vm_avail_h}."
  # < 20 GiB free is too little for a meaningful guest disk image.
  if [ "${vm_avail:-0}" -lt 20971520 ]; then
    note_warn "Wenig freier Platz in $VM_DIR (${vm_avail_h}). Ein qcow2-Image waechst mit der Nutzung."
  else
    ok "Genug Platz in $VM_DIR frei (${vm_avail_h})."
  fi
  # btrfs + qcow2 means double copy-on-write; make-disk.sh sets chattr +C.
  if [ "$vm_fstype" = "btrfs" ]; then
    info "VM_DIR liegt auf btrfs: doppeltes CoW vermeiden, make-disk.sh setzt 'chattr +C' (siehe Kapitel 03)."
  fi
else
  note_warn "VM_DIR existiert nicht: $VM_DIR. Per 'sudo mkdir -p $VM_DIR && sudo chown \"\$USER\" $VM_DIR' anlegen."
fi

# --- nested virtualization --------------------------------------------------
section "Nested Virtualisierung"
nested_param=/sys/module/kvm_amd/parameters/nested
[ -e "$nested_param" ] || nested_param=/sys/module/kvm_intel/parameters/nested
if [ -r "$nested_param" ]; then
  nested_val="$(cat "$nested_param" 2>/dev/null)"
  case "$nested_val" in
    Y|1) ok "Nested Virtualisierung aktiv ($nested_val)." ;;
    N|0) info "Nested Virtualisierung deaktiviert ($nested_val). Fuer VM-in-VM noetig, sonst egal." ;;
    *)   info "Nested-Virtualisierung-Status: $nested_val." ;;
  esac
else
  info "Nested-Virtualisierung-Parameter nicht lesbar (kvm-Modul evtl. nicht geladen). Fuer den Normalbetrieb egal."
fi

# --- OVMF firmware ----------------------------------------------------------
section "UEFI-Firmware (OVMF)"
for fw in "$OVMF_CODE" "$OVMF_VARS_TEMPLATE"; do
  if [ -r "$fw" ]; then
    ok "OVMF-Datei vorhanden: $fw"
  else
    note_warn "OVMF-Datei fehlt oder unlesbar: $fw (Paket ovmf, siehe Kapitel 06)."
  fi
done

# --- summary ----------------------------------------------------------------
section "Zusammenfassung"
if [ "${#WARNINGS[@]}" -eq 0 ]; then
  ok "Alle Checks bestanden. Host ist bereit fuer QEMU/KVM/libvirt."
else
  warn "${#WARNINGS[@]} Warnung(en) gesammelt:"
  for w in "${WARNINGS[@]}"; do
    log "  - $w"
  done
  log ""
  log "Behebe die Punkte oben (Kapitel 01 erklaert die Voraussetzungen) und fuehre den Check erneut aus."
fi
