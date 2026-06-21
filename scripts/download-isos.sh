#!/usr/bin/env bash
# download-isos.sh: laedt ein Kali- oder CachyOS-ISO nach ISO_DIR und
# verifiziert es (sha256, GPG wo moeglich). Verify before trust beginnt beim
# Installationsmedium -- gerade bei Kali als Offensiv-Distro (siehe Kapitel 09).
set -euo pipefail

# shellcheck source=lib/common.sh disable=SC1091
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/lib/common.sh"

usage() {
  cat >&2 <<'EOF'
download-isos.sh -- Installations-ISO laden und verifizieren.

Aufruf:
  download-isos.sh {kali|cachyos} [--url URL] [--no-verify] [--yes]

Argumente:
  kali | cachyos     Welche Distribution geladen wird.

Optionen:
  --url URL          ISO-URL ueberschreiben (sonst die im Skript hinterlegte).
                     Die hinterlegten URLs koennen veralten -- pruefe die
                     aktuelle Adresse und Pruefsumme auf der offiziellen Seite.
  --no-verify        Verifikation (sha256 + GPG) ueberspringen. Nicht empfohlen;
                     fragt vorher nach (Verify before trust).
  --yes, -y          Rueckfragen mit ja beantworten (nicht-interaktiv).
  --help, -h         Diese Hilfe anzeigen.

Beispiele:
  download-isos.sh kali
  download-isos.sh cachyos --url https://mirror.example/cachyos.iso
EOF
}

# Hard-coded fallbacks. These point at the projects' own redirectors that always
# resolve to the current release, but mirrors and filenames drift -- always
# cross-check against the official site, never trust a baked-in URL blindly.
KALI_INFO_URL="https://www.kali.org/get-kali/#kali-installer-images"
KALI_URL="https://cdimage.kali.org/current/kali-linux-2025.2-installer-amd64.iso"
KALI_SUMS_URL="https://cdimage.kali.org/current/SHA256SUMS"
KALI_SUMS_SIG_URL="https://cdimage.kali.org/current/SHA256SUMS.gpg"
# Kali signs its SHA256SUMS with the Kali Linux Repository key.
KALI_GPG_KEYID="44C6513A8E4FB3D30875F758ED444FF07D8D0BF6"
KALI_GPG_FINGERPRINT="827C8569F2518CC677FECA1AED65462EC8D5E4C5"

CACHYOS_INFO_URL="https://cachyos.org/download/"
CACHYOS_URL="https://mirror.cachyos.org/ISO/desktop/250202/cachyos-desktop-linux-250202.iso"
CACHYOS_SUMS_URL="https://mirror.cachyos.org/ISO/desktop/250202/cachyos-desktop-linux-250202.iso.sha256"

main() {
  local distro="" url="" verify=1
  while [ $# -gt 0 ]; do
    case "$1" in
      kali|cachyos)
        [ -n "$distro" ] && die "Distribution doppelt angegeben: '$distro' und '$1'."
        distro="$1"
        ;;
      --url)
        [ $# -ge 2 ] || die "--url braucht eine Adresse als Argument."
        url="$2"; shift
        ;;
      --url=*) url="${1#--url=}" ;;
      --no-verify) verify=0 ;;
      # ASSUME_YES is read by confirm() in common.sh; export so shellcheck and
      # the sourced library agree it is used across files.
      --yes|-y) export ASSUME_YES=1 ;;
      --help|-h) usage; return 0 ;;
      --) shift; break ;;
      -*) usage; die "Unbekannte Option: $1" ;;
      *)  usage; die "Unbekanntes Argument: $1" ;;
    esac
    shift
  done

  [ -n "$distro" ] || { usage; die "Bitte 'kali' oder 'cachyos' angeben."; }

  # curl pulls the media and the checksum files; sha256sum verifies the image.
  need curl
  need sha256sum

  local info_url iso_url sums_url sums_sig_url=""
  local gpg_keyid="" gpg_fingerprint=""
  case "$distro" in
    kali)
      info_url="$KALI_INFO_URL"
      iso_url="${url:-$KALI_URL}"
      sums_url="$KALI_SUMS_URL"
      sums_sig_url="$KALI_SUMS_SIG_URL"
      gpg_keyid="$KALI_GPG_KEYID"
      gpg_fingerprint="$KALI_GPG_FINGERPRINT"
      ;;
    cachyos)
      info_url="$CACHYOS_INFO_URL"
      iso_url="${url:-$CACHYOS_URL}"
      sums_url="$CACHYOS_SUMS_URL"
      # CachyOS publishes a plain .sha256 next to the ISO, no detached GPG sig.
      ;;
  esac

  local iso_name; iso_name="$(basename "$iso_url")"
  local iso_path="$ISO_DIR/$iso_name"

  section "ISO laden: $distro"
  info "Quelle:    $iso_url"
  info "Ziel:      $iso_path"
  warn "Die hinterlegte URL kann veralten. Gleiche Adresse und Pruefsumme bei"
  warn "Bedarf gegen die offizielle Seite ab: $info_url"

  mkdir -p "$ISO_DIR"

  download "$iso_url" "$iso_path"

  if [ "$verify" -eq 0 ]; then
    warn "Verifikation uebersprungen (--no-verify). Das ISO ist NICHT geprueft."
    confirm "Ohne Pruefung fortfahren? Verify before trust -- gerade bei Kali heikel." \
      || die "Abgebrochen. Verifiziere das ISO oder lade es aus vertrauenswuerdiger Quelle."
    ok "ISO liegt unter $iso_path (ungeprueft)."
    printf '%s\n' "$iso_path"
    return 0
  fi

  verify_iso "$distro" "$iso_path" "$iso_name" "$sums_url" "$sums_sig_url" \
    "$gpg_keyid" "$gpg_fingerprint"

  ok "ISO verifiziert und bereit: $iso_path"
  # The verified path on stdout so other scripts can capture it.
  printf '%s\n' "$iso_path"
}

# download URL DEST -- fetch into a temp file, only move into place on success.
# Skips the transfer if DEST already exists (idempotent); never leaves a
# half-downloaded file under the real name.
download() {
  local url="$1" dest="$2"
  if [ -f "$dest" ]; then
    info "Datei existiert bereits, ueberspringe Download: $dest"
    if confirm "Erneut herunterladen und ueberschreiben?"; then
      :
    else
      return 0
    fi
  fi
  local tmp="$dest.part"
  info "Lade herunter (Abbruch laesst sich mit erneutem Aufruf fortsetzen) ..."
  # -L follows redirects, -C - resumes a partial .part, -f fails on HTTP errors.
  curl -fL -C - -o "$tmp" "$url" \
    || die "Download fehlgeschlagen: $url"
  mv -f "$tmp" "$dest"
  ok "Heruntergeladen: $dest"
}

# verify_iso DISTRO ISO_PATH ISO_NAME SUMS_URL SUMS_SIG_URL GPG_KEYID GPG_FP
# Verifies sha256 against the published SUMS file and, where a detached
# signature plus a known key exist, the SUMS file's GPG signature.
verify_iso() {
  local distro="$1" iso_path="$2" iso_name="$3" sums_url="$4"
  local sums_sig_url="$5" gpg_keyid="$6" gpg_fingerprint="$7"

  section "Verifizieren: $distro"

  local sums_path="$ISO_DIR/$iso_name.SHA256SUMS"
  info "Lade Pruefsummen: $sums_url"
  curl -fL -o "$sums_path" "$sums_url" \
    || die "Pruefsummen-Datei nicht erreichbar: $sums_url"

  verify_sha256 "$iso_path" "$iso_name" "$sums_path"

  # GPG only where the project ships a detached signature and we know the key.
  if [ -n "$sums_sig_url" ] && [ -n "$gpg_keyid" ]; then
    if has gpg; then
      verify_gpg "$sums_path" "$sums_sig_url" "$gpg_keyid" "$gpg_fingerprint"
    else
      warn "gpg nicht installiert -- GPG-Signatur der Pruefsummen nicht geprueft."
      warn "Fuer die volle Kette: sudo apt install gnupg, dann erneut ausfuehren."
    fi
  else
    warn "Diese Quelle liefert keine GPG-Signatur der Pruefsummen."
    warn "Die sha256-Summe stammt von derselben Seite wie das ISO -- gleiche sie"
    warn "zusaetzlich von Hand gegen die offizielle Seite ab."
  fi
}

# verify_sha256 ISO_PATH ISO_NAME SUMS_PATH -- compare the ISO's sha256 against
# the matching line in the published SUMS file.
verify_sha256() {
  local iso_path="$1" iso_name="$2" sums_path="$3"
  info "Pruefe sha256 von $iso_name ..."

  # Pull the one line for our file so sha256sum -c does not choke on entries for
  # images we did not download. SUMS files list the bare filename.
  local expected
  expected="$(awk -v f="$iso_name" '$2 == f || $2 == "*"f {print $1}' "$sums_path" | head -n1)"
  [ -n "$expected" ] \
    || die "Keine Pruefsumme fuer '$iso_name' in der SUMS-Datei gefunden. Falsche Datei oder veraltete URL?"

  local actual
  actual="$(sha256sum "$iso_path" | awk '{print $1}')"

  if [ "$actual" = "$expected" ]; then
    ok "sha256 stimmt ueberein."
    log "  erwartet:  $expected"
  else
    err "sha256 STIMMT NICHT. Die Datei ist beschaedigt oder manipuliert."
    log "  erwartet:  $expected"
    log "  errechnet: $actual"
    die "Verifikation fehlgeschlagen -- ISO nicht verwenden, neu laden."
  fi
}

# verify_gpg SUMS_PATH SUMS_SIG_URL KEYID FINGERPRINT -- fetch the detached
# signature, import the publisher key into a throwaway keyring and verify the
# SUMS file. A dedicated keyring keeps the user's real keyring untouched.
verify_gpg() {
  local sums_path="$1" sums_sig_url="$2" keyid="$3" fingerprint="$4"

  local sig_path="$sums_path.gpg"
  info "Lade GPG-Signatur: $sums_sig_url"
  curl -fL -o "$sig_path" "$sums_sig_url" \
    || die "GPG-Signatur nicht erreichbar: $sums_sig_url"

  local gnupghome
  gnupghome="$(mktemp -d)"
  chmod 700 "$gnupghome"
  # Clean up the temporary keyring no matter how we leave this function.
  trap 'rm -rf "$gnupghome"' RETURN

  info "Importiere Schluessel $keyid ..."
  if ! gpg --homedir "$gnupghome" --batch --keyserver hkps://keyserver.ubuntu.com \
        --recv-keys "$keyid" >/dev/null 2>&1; then
    warn "Schluessel-Import vom Keyserver fehlgeschlagen (Netz/Keyserver?)."
    warn "GPG-Signatur konnte nicht geprueft werden -- sha256 gilt trotzdem."
    warn "Pruefe den Fingerprint von Hand: $fingerprint"
    return 0
  fi

  info "Pruefe Signatur der Pruefsummen-Datei ..."
  if gpg --homedir "$gnupghome" --batch --status-fd 1 \
        --verify "$sig_path" "$sums_path" 2>/dev/null \
        | grep -q "VALIDSIG"; then
    ok "GPG-Signatur gueltig."
    log "  Fingerprint (gegen offizielle Seite abgleichen): $fingerprint"
  else
    err "GPG-Signatur UNGUELTIG. Pruefsummen-Datei nicht vertrauenswuerdig."
    die "Verifikation fehlgeschlagen -- ISO nicht verwenden."
  fi
}

main "$@"
