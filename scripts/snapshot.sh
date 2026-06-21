#!/usr/bin/env bash
# snapshot.sh: thin virsh wrapper for libvirt VM snapshots.
# Bundles the four everyday operations (create/list/revert/delete) so the
# repeated -c "$LIBVIRT_URI" flags and the confirm-before-destroy prompt are
# handled in one place. See chapters/08-snapshots-backups.md for the why.
set -euo pipefail

# shellcheck source=scripts/lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<EOF
Aufruf: snapshot.sh {create|list|revert|delete} VM [SNAPNAME]

libvirt-Snapshot-Wrapper (interne qcow2-Snapshots, virsh).

Aktionen:
  create VM SNAPNAME   Legt den Snapshot SNAPNAME fuer VM an (--atomic).
  list   VM            Listet alle Snapshots der VM auf.
  revert VM SNAPNAME   Springt zurueck auf SNAPNAME (verwirft den aktuellen
                       Stand seit dem Snapshot -> fragt vorher nach).
  delete VM SNAPNAME   Loescht SNAPNAME (nicht die VM -> fragt vorher nach).

Optionen:
  -y, --yes    Bestaetigungen ueberspringen (nicht-interaktiv).
  -h, --help   Diese Hilfe anzeigen.

Beispiele:
  snapshot.sh create kali clean
  snapshot.sh list   kali
  snapshot.sh revert kali clean
  snapshot.sh delete kali clean

VMs werden ueber LIBVIRT_URI ($LIBVIRT_URI) angesprochen, ohne sudo
(Mitgliedschaft in der Gruppe libvirt vorausgesetzt).
EOF
}

# Parse flags first so --yes/--help work in any position, then keep the rest
# as positional args (action, vm, snapname).
ASSUME_YES="${ASSUME_YES:-0}"
ARGS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    -y|--yes)  ASSUME_YES=1 ;;
    --)        shift; while [ "$#" -gt 0 ]; do ARGS+=("$1"); shift; done; break ;;
    -*)        usage; die "Unbekannte Option: $1" ;;
    *)         ARGS+=("$1") ;;
  esac
  shift
done
export ASSUME_YES

# virsh needs libvirt; fail early with a chapter pointer instead of a raw error.
need virsh

# A snapshot name from the CLI is fed straight into virsh, so reject anything
# that is not a plain identifier rather than passing surprises through.
valid_snapname() {
  case "$1" in
    *[!A-Za-z0-9._-]*|'') return 1 ;;
    *) return 0 ;;
  esac
}

# Refuse early if the domain is unknown, with a clearer message than virsh's.
require_vm() {
  local vm="$1"
  virsh -c "$LIBVIRT_URI" dominfo "$vm" >/dev/null 2>&1 \
    || die "VM nicht gefunden: $vm (vorhandene zeigt 'virsh -c $LIBVIRT_URI list --all')"
}

do_create() {
  local vm="$1" snap="$2"
  valid_snapname "$snap" || die "Ungueltiger Snapshot-Name: $snap (erlaubt: Buchstaben, Ziffern, . _ -)"
  require_vm "$vm"
  info "Lege Snapshot '$snap' fuer VM '$vm' an ..."
  virsh -c "$LIBVIRT_URI" snapshot-create-as "$vm" \
    --name "$snap" \
    --description "snapshot.sh: $snap" \
    --atomic
  ok "Snapshot '$snap' angelegt."
}

do_list() {
  local vm="$1"
  require_vm "$vm"
  # snapshot-list writes its table to stdout; let it through unfiltered.
  virsh -c "$LIBVIRT_URI" snapshot-list "$vm"
}

do_revert() {
  local vm="$1" snap="$2"
  valid_snapname "$snap" || die "Ungueltiger Snapshot-Name: $snap"
  require_vm "$vm"
  # Revert is destructive for the *current* run: everything since the snapshot
  # is discarded, so it sits behind confirm like delete does.
  warn "Revert verwirft alles, was seit Snapshot '$snap' in VM '$vm' passiert ist."
  confirm "VM '$vm' auf Snapshot '$snap' zuruecksetzen?" \
    || die "Abgebrochen."
  virsh -c "$LIBVIRT_URI" snapshot-revert "$vm" --snapshotname "$snap"
  ok "VM '$vm' auf Snapshot '$snap' zurueckgesetzt."
}

do_delete() {
  local vm="$1" snap="$2"
  valid_snapname "$snap" || die "Ungueltiger Snapshot-Name: $snap"
  require_vm "$vm"
  warn "Snapshot '$snap' der VM '$vm' wird geloescht (die VM selbst bleibt)."
  confirm "Snapshot '$snap' wirklich loeschen?" \
    || die "Abgebrochen."
  virsh -c "$LIBVIRT_URI" snapshot-delete "$vm" --snapshotname "$snap"
  ok "Snapshot '$snap' geloescht."
}

main() {
  [ "${#ARGS[@]}" -ge 1 ] || { usage; die "Aktion fehlt."; }

  local action="${ARGS[0]}"
  local vm="${ARGS[1]:-}"
  local snap="${ARGS[2]:-}"

  case "$action" in
    create|revert|delete)
      [ -n "$vm" ]   || { usage; die "VM fehlt."; }
      [ -n "$snap" ] || { usage; die "SNAPNAME fehlt fuer Aktion '$action'."; }
      "do_$action" "$vm" "$snap"
      ;;
    list)
      [ -n "$vm" ] || { usage; die "VM fehlt."; }
      do_list "$vm"
      ;;
    *)
      usage
      die "Unbekannte Aktion: $action (erlaubt: create, list, revert, delete)"
      ;;
  esac
}

main
