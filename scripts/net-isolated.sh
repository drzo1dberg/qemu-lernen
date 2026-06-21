#!/usr/bin/env bash
# net-isolated.sh: manage an isolated libvirt network (forward mode none)
# for the Kali VM. Isolated means no NAT and no host route: guests on this
# network can only talk to each other, never to the host LAN or the internet.
# That is the safe default for an offensive distro (see chapters/09-kali-vm-sicher.md).
set -euo pipefail

# Path is resolved at runtime from this file's real location, so shellcheck
# cannot follow it statically; the source= hint covers `shellcheck -x`.
# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<EOF
net-isolated.sh - verwaltet ein isoliertes libvirt-Netz (forward mode none).

Aufruf:
  ./scripts/net-isolated.sh {create|start|stop|destroy|status} [NAME]

Aktionen:
  create    Netz definieren (net-define), starten und auf Autostart setzen.
  start     Vorhandenes Netz starten (net-start).
  stop      Laufendes Netz stoppen (net-destroy, Definition bleibt).
  destroy   Netz stoppen UND Definition entfernen (net-undefine). Destruktiv.
  status    Netz-Info anzeigen (net-info) plus Zustand aus net-list.

Argumente:
  NAME      Name des Netzes (Default: \$NET_ISOLATED = '$NET_ISOLATED').

Optionen:
  -y, --yes   Rueckfragen automatisch bejahen (nicht-interaktiv).
  -h, --help  Diese Hilfe anzeigen.

Ein isoliertes Netz hat kein NAT und keine Host-Route: Gaeste erreichen nur
sich gegenseitig, nicht das Host-LAN oder das Internet. Sicherer Default fuer
Kali. Fuer ein kurzes Update-Fenster stattdessen das NAT-Netz '$NET_DEFAULT'
nutzen (siehe Kapitel 04 und 09).
EOF
}

# Parse flags first, then keep the positional action/name. --yes maps onto the
# ASSUME_YES that common.sh's confirm() honours.
ACTION=""
NAME=""
positional=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    # confirm() in common.sh reads ASSUME_YES; export so it crosses scopes.
    -y|--yes)  export ASSUME_YES=1 ;;
    --)        shift; while [ $# -gt 0 ]; do positional+=("$1"); shift; done; break ;;
    -*)        usage; die "Unbekannte Option: $1" ;;
    *)         positional+=("$1") ;;
  esac
  shift
done

if [ "${#positional[@]}" -eq 0 ]; then
  usage
  die "Aktion fehlt: create|start|stop|destroy|status erwartet."
fi
ACTION="${positional[0]}"
NAME="${positional[1]:-$NET_ISOLATED}"

need virsh

# Thin wrapper so every libvirt call hits the system instance (qemu:///system),
# not the per-user session. The user is in group 'libvirt', so no sudo.
vsh() { virsh -c "$LIBVIRT_URI" "$@"; }

# True if the network is defined at all (persistent or transient).
net_exists() {
  vsh net-list --all --name 2>/dev/null | grep -Fxq -- "$NAME"
}

# True if the network is currently active.
net_active() {
  vsh net-list --name 2>/dev/null | grep -Fxq -- "$NAME"
}

# Build the network XML on stdout. forward mode none = truly isolated: no NAT,
# no host route. No <ip> block on purpose, so libvirt puts no address on the
# bridge and runs no dnsmasq; guests use static addressing among themselves.
net_xml() {
  cat <<EOF
<network>
  <name>$NAME</name>
  <forward mode='none'/>
  <bridge stp='on' delay='0'/>
</network>
EOF
}

do_create() {
  if net_exists; then
    warn "Netz '$NAME' ist bereits definiert. Nichts zu tun."
    info "Status pruefen: ./scripts/net-isolated.sh status $NAME"
    return 0
  fi
  section "Isoliertes Netz '$NAME' anlegen"

  # net-define wants a file, so write the XML to a temp file and clean it up.
  local xml
  xml="$(mktemp)"
  # shellcheck disable=SC2064
  # Expand $xml now: we want this exact path removed on exit, even if NAME changes.
  trap "rm -f '$xml'" RETURN
  net_xml >"$xml"

  vsh net-define "$xml"
  vsh net-start "$NAME"
  vsh net-autostart "$NAME"
  ok "Netz '$NAME' definiert, gestartet und auf Autostart gesetzt (forward mode none)."
  info "Gaeste an diesem Netz erreichen weder Host-LAN noch Internet."
  info "Verwendung in virt-install: --network network=$NAME,model=virtio"
}

do_start() {
  if ! net_exists; then
    die "Netz '$NAME' ist nicht definiert. Zuerst anlegen: ./scripts/net-isolated.sh create $NAME"
  fi
  if net_active; then
    warn "Netz '$NAME' laeuft bereits."
    return 0
  fi
  vsh net-start "$NAME"
  ok "Netz '$NAME' gestartet."
}

do_stop() {
  if ! net_exists; then
    die "Netz '$NAME' ist nicht definiert."
  fi
  if ! net_active; then
    warn "Netz '$NAME' laeuft nicht."
    return 0
  fi
  # net-destroy only stops the running network; the persistent definition stays.
  vsh net-destroy "$NAME"
  ok "Netz '$NAME' gestoppt (Definition bleibt erhalten)."
}

do_destroy() {
  if ! net_exists; then
    warn "Netz '$NAME' ist nicht definiert. Nichts zu entfernen."
    return 0
  fi
  confirm "Netz '$NAME' stoppen UND Definition dauerhaft entfernen?" || die "Abgebrochen."
  section "Isoliertes Netz '$NAME' entfernen"
  # Stop it first if it is still running; undefine alone leaves it active.
  if net_active; then
    vsh net-destroy "$NAME"
  fi
  vsh net-undefine "$NAME"
  ok "Netz '$NAME' gestoppt und entfernt."
}

do_status() {
  if ! net_exists; then
    die "Netz '$NAME' ist nicht definiert. Anlegen: ./scripts/net-isolated.sh create $NAME"
  fi
  section "Netz '$NAME'"
  vsh net-info "$NAME" >&2
  if net_active; then
    ok "Netz '$NAME' ist aktiv."
  else
    warn "Netz '$NAME' ist definiert, aber nicht aktiv (start zum Aktivieren)."
  fi
}

case "$ACTION" in
  create)  do_create ;;
  start)   do_start ;;
  stop)    do_stop ;;
  destroy) do_destroy ;;
  status)  do_status ;;
  *)
    usage
    die "Unbekannte Aktion: $ACTION (erwartet: create|start|stop|destroy|status)."
    ;;
esac
