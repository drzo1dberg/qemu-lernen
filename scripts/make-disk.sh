#!/usr/bin/env bash
# make-disk.sh: create a VM disk image (qcow2 or raw) in VM_DIR, optionally as a
# copy-on-write overlay on a backing file. On btrfs the target directory gets
# chattr +C so new images skip the filesystem's own CoW -- qcow2 already does
# CoW, so double CoW would fragment the image badly (see Kapitel 03).
set -euo pipefail

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<'EOF'
make-disk.sh -- Disk-Image (qcow2/raw) in VM_DIR anlegen

Aufruf:
  ./scripts/make-disk.sh NAME SIZE [--backing BASE] [--format qcow2|raw]

Argumente:
  NAME              Basisname des Images (ohne Endung), z.B. kali
  SIZE              Groesse, z.B. 40G oder 60G (qemu-img-Syntax)

Optionen:
  --backing BASE    Backing-File: legt ein wegwerfbares CoW-Overlay ueber BASE an
                    (erzwingt Format qcow2). BASE als Pfad oder Name in VM_DIR.
  --format FMT      qcow2 (Default) oder raw. raw ignoriert SIZE bei --backing.
  -y, --yes         Nicht nachfragen (non-interaktiv), ASSUME_YES=1.
  -h, --help        Diese Hilfe.

Beispiele:
  ./scripts/make-disk.sh kali 40G
  ./scripts/make-disk.sh experiment 0 --backing kali.qcow2
  ./scripts/make-disk.sh archraw 60G --format raw
EOF
}

main() {
  need qemu-img

  local name="" size="" backing="" format="qcow2"

  # Parse args. NAME and SIZE are the first two positionals in order; flags may
  # appear anywhere. SIZE may be a placeholder like 0 when --backing is used,
  # because the overlay inherits its virtual size from the backing file.
  local -a positionals=()
  while [ $# -gt 0 ]; do
    case "$1" in
      --backing)
        [ $# -ge 2 ] || die "--backing braucht ein Argument (Basis-Image)"
        backing="$2"; shift 2 ;;
      --backing=*)
        backing="${1#*=}"; shift ;;
      --format)
        [ $# -ge 2 ] || die "--format braucht ein Argument (qcow2 oder raw)"
        format="$2"; shift 2 ;;
      --format=*)
        format="${1#*=}"; shift ;;
      -y|--yes)
        # Consumed by confirm() in common.sh; shellcheck cannot see that use.
        # shellcheck disable=SC2034
        ASSUME_YES=1; shift ;;
      -h|--help)
        usage; exit 0 ;;
      --)
        shift
        while [ $# -gt 0 ]; do positionals+=("$1"); shift; done ;;
      -*)
        usage; die "Unbekannte Option: $1" ;;
      *)
        positionals+=("$1"); shift ;;
    esac
  done

  [ "${#positionals[@]}" -ge 1 ] || { usage; die "NAME fehlt."; }
  name="${positionals[0]}"
  [ "${#positionals[@]}" -ge 2 ] && size="${positionals[1]}"
  [ "${#positionals[@]}" -le 2 ] || { usage; die "Zu viele Argumente."; }

  case "$format" in
    qcow2|raw) ;;
    *) die "Ungueltiges Format: $format (erlaubt: qcow2, raw)" ;;
  esac

  # raw cannot reference a backing file; CoW overlays are a qcow2 feature.
  if [ -n "$backing" ] && [ "$format" = raw ]; then
    die "raw unterstuetzt kein Backing-File. Nutze --format qcow2 fuer Overlays."
  fi

  # Without a backing file a size is mandatory -- there is nothing to inherit it
  # from. With a backing file the overlay inherits the size, so it is optional.
  if [ -z "$backing" ] && [ -z "$size" ]; then
    usage; die "SIZE fehlt (z.B. 40G). Nur bei --backing optional."
  fi

  local target="$VM_DIR/${name}.${format}"

  section "Disk-Image anlegen"
  info "Ziel:    $target"
  info "Format:  $format"
  if [ -n "$backing" ]; then
    info "Overlay ueber Backing-File (CoW)"
  else
    info "Groesse: $size"
  fi

  # Ensure VM_DIR exists before we probe its filesystem or write into it.
  if [ ! -d "$VM_DIR" ]; then
    if confirm "VM_DIR existiert nicht: $VM_DIR -- jetzt anlegen?"; then
      mkdir -p "$VM_DIR" || die "Konnte $VM_DIR nicht anlegen (Rechte? mit sudo vorab anlegen)."
      ok "Verzeichnis angelegt: $VM_DIR"
    else
      die "Abgebrochen: kein Zielverzeichnis."
    fi
  fi

  set_nocow "$VM_DIR"

  # Resolve the backing file: accept either an absolute/relative path or a bare
  # name that lives in VM_DIR. Probe its format so the overlay records it
  # explicitly (-F), which qemu-img otherwise warns about.
  local backing_path="" backing_fmt=""
  if [ -n "$backing" ]; then
    if [ -e "$backing" ]; then
      backing_path="$backing"
    elif [ -e "$VM_DIR/$backing" ]; then
      backing_path="$VM_DIR/$backing"
    else
      die "Backing-File nicht gefunden: $backing (weder als Pfad noch in $VM_DIR)"
    fi
    # The plain "file format:" line of human output is the top-level image
    # format. The JSON output nests a child node whose own "format" is "file"
    # (the raw protocol layer), so parsing JSON naively picks the wrong value.
    backing_fmt="$(qemu-img info -- "$backing_path" \
      | sed -n 's/^file format:[[:space:]]*//p' | head -n1)"
    [ -n "$backing_fmt" ] || die "Konnte Format des Backing-Files nicht ermitteln: $backing_path"
    info "Backing: $backing_path (Format $backing_fmt)"
  fi

  # Overwriting an existing image destroys its contents -- always confirm first.
  if [ -e "$target" ]; then
    warn "Datei existiert bereits: $target"
    confirm "Ueberschreiben (vorhandene Daten gehen verloren)?" \
      || die "Abgebrochen: $target bleibt unveraendert."
  fi

  # Build the qemu-img create command. With a backing file the size argument is
  # omitted entirely so the overlay inherits the backing image's virtual size.
  local -a cmd=(qemu-img create -f "$format")
  if [ -n "$backing_path" ]; then
    cmd+=(-b "$backing_path" -F "$backing_fmt")
  fi
  cmd+=(-- "$target")
  if [ -z "$backing_path" ]; then
    cmd+=("$size")
  fi

  info "Befehl: ${cmd[*]}"
  "${cmd[@]}" || die "qemu-img create fehlgeschlagen."

  ok "Image erstellt: $target"

  # Show the result so the user can verify virtual vs. actual size (thin
  # provisioning) and the backing chain -- "verify before trust".
  section "qemu-img info"
  qemu-img info -- "$target" >&2 || true

  # stdout carries only the resulting path, so callers can capture it.
  printf '%s\n' "$target"
}

# Set the no-CoW attribute on a directory when it sits on btrfs. chattr +C only
# affects files created afterwards, so this must run before qemu-img create.
# Not fatal on failure: other filesystems (ext4, xfs) do not support it and that
# is fine -- the flag is purely a btrfs fragmentation workaround.
set_nocow() {
  local dir="$1"
  local fstype
  fstype="$(stat -f -c %T -- "$dir" 2>/dev/null || true)"
  if [ "$fstype" != "btrfs" ]; then
    return 0
  fi
  if ! has chattr; then
    warn "chattr fehlt (Paket e2fsprogs) -- kann +C auf btrfs nicht setzen."
    return 0
  fi
  # Check the current attributes; skip if +C is already present (idempotent).
  local attrs
  attrs="$(lsattr -d -- "$dir" 2>/dev/null | awk '{print $1}')"
  if printf '%s' "$attrs" | grep -q 'C'; then
    info "btrfs: nodatacow (+C) bereits gesetzt auf $dir"
    return 0
  fi
  if chattr +C -- "$dir" 2>/dev/null; then
    ok "btrfs: nodatacow (+C) gesetzt auf $dir -- neue Images umgehen doppeltes CoW"
  else
    warn "btrfs: chattr +C auf $dir fehlgeschlagen (Rechte?). Images fragmentieren ggf. staerker."
  fi
}

main "$@"
