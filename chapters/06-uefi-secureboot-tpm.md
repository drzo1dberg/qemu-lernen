# UEFI, Secure Boot und TPM

## Warum es zählt

Solange du nur ein Live-ISO bootest, ist die Firmware egal — fast jedes System
startet im alten BIOS-Modus (SeaBIOS in QEMU). Sobald du aber ein modernes
Gast-System dauerhaft installierst, kommt UEFI ins Spiel, und mit ihm zwei
Mechanismen, die du verstehen musst, bevor du sie an- oder abschaltest: **Secure
Boot** (die Firmware verifiziert, dass nur signierte Bootloader/Kernel starten)
und das **TPM** (ein Krypto-Coprozessor, an den sich Festplatten-Verschlüsselung
und Integritätsprüfung binden lassen). Beide sind heute oft Voraussetzung — Windows
11 verlangt TPM 2.0 und Secure Boot, manche Distributionen prüfen Secure Boot, und
LUKS lässt sich an einen TPM-Zustand binden, sodass die Platte nur bei
unverändertem Boot-Stack aufschließt.

Der Grund, warum das ein eigenes Kapitel verdient: Bei UEFI ist die Firmware nicht
mehr ein anonymer ROM-Chip, sondern ein **Paar aus zwei Dateien** — schreibgeschütztem
Code und einem pro-VM beschreibbaren Variablen-Speicher. Wer das verwechselt,
teilt aus Versehen Secure-Boot-Schlüssel zwischen VMs oder verliert seine
Boot-Einträge. Dieses Kapitel klärt das *Warum* hinter der Trennung, zeigt die
rohen pflash-Flags und ihr libvirt-Pendant und erklärt, wie das emulierte TPM auf
diesem Host zustande kommt.

Die Host-Lage ist günstig: Debian 13 bringt **OVMF 2025.02** als
UEFI-Firmware mit (Paket `ovmf`), und **swtpm 0.7.1** plus `swtpm-tools` liefern
ein emuliertes TPM 2.0. Beides ist bereits installiert (siehe
[Kapitel 01](01-host-voraussetzungen.md)) — du musst nichts nachrüsten.

## BIOS oder UEFI — und warum UEFI

QEMU bootet einen Gast standardmäßig mit **SeaBIOS**, einer Implementierung des
alten PC-BIOS. Das reicht zum Anschauen eines ISOs ([Kapitel 02](02-erstes-iso-booten.md))
und ist robust, kennt aber kein Secure Boot und keine GPT-typische
EFI-Systempartition als erste Bürgerin. Sobald ein Gast **als UEFI-System**
installiert werden soll — und das wollen unsere beiden Ziel-VMs —, brauchst du
echte UEFI-Firmware. Die liefert auf x86 das Projekt **OVMF** (Open Virtual Machine
Firmware), eine für QEMU gebaute Variante von EDK2/TianoCore.

Faustregel: Live-ISO nur anschauen → BIOS reicht. Etwas installieren, das später
laufen soll → von Anfang an UEFI, damit Installer und Bootloader im richtigen Modus
aufsetzen. Den Modus später zu wechseln, bedeutet praktisch Neuinstallation des
Bootloaders — also lieber gleich richtig.

## OVMF: warum CODE und VARS getrennt sind

OVMF kommt als **zwei** Dateien, und diese Trennung ist der zentrale Punkt des
ganzen Kapitels:

| Datei | Rolle | Zugriff |
|---|---|---|
| `OVMF_CODE_4M.fd` | der ausführbare Firmware-Code (EDK2) | **read-only**, von allen VMs geteilt |
| `OVMF_VARS_4M.fd` | der NVRAM-Variablenspeicher (Boot-Einträge, Secure-Boot-Schlüssel) | **beschreibbar, pro VM eine eigene Kopie** |

Auf echter Hardware sitzen Firmware-Code und ihre Variablen gemeinsam in einem
Flash-Chip auf dem Mainboard. QEMU bildet genau das nach — zwei emulierte
Flash-Bereiche (`pflash`) —, trennt die beiden aber bewusst in zwei Dateien. Der
Grund: Der **Code** ändert sich nie zur Laufzeit und kann gefahrlos read-only von
allen VMs geteilt werden (und beim Distributions-Update zentral aktualisiert
werden). Der **Variablenspeicher** dagegen gehört zu *einer* VM: Hier liegen ihre
Boot-Reihenfolge, ihre UEFI-Einstellungen und — bei Secure Boot — ihre
eingetragenen Schlüssel. Würden zwei VMs sich dieselbe VARS-Datei teilen,
überschrieben sie sich gegenseitig die Boot-Einträge und Schlüssel.

Die Konsequenz fürs Vorgehen: `OVMF_CODE_4M.fd` wird **read-only** eingebunden;
von `OVMF_VARS_4M.fd` wird **pro VM eine beschreibbare Kopie** angelegt. Auf diesem
Host liegen die Dateien (Debian-Paket `ovmf`) hier:

```bash
/usr/share/OVMF/OVMF_CODE_4M.fd          # Firmware-Code (read-only Vorlage)
/usr/share/OVMF/OVMF_VARS_4M.fd          # leerer NVRAM (Vorlage zum Kopieren)
```

In der zentralen Konfiguration ([`config.env`](../config.env.example)) stehen genau
diese Pfade als `OVMF_CODE` und `OVMF_VARS_TEMPLATE`. Das Wort *TEMPLATE* im Namen
ist Absicht: Die Datei wird nie direkt benutzt, sondern kopiert.

## Die rohen pflash-Flags

So bindet man UEFI mit der rohen `qemu-system-x86_64`-CLI ein — zwei
`-drive if=pflash`-Einträge, in genau dieser Reihenfolge (CODE zuerst, VARS
danach):

```bash
# 1. Vorlage einmalig zu einer pro-VM beschreibbaren Kopie machen
cp /usr/share/OVMF/OVMF_VARS_4M.fd /storage/vms/cachyos_VARS.fd

# 2. beide pflash-Bereiche an QEMU geben
qemu-system-x86_64 \
  -enable-kvm -machine q35 -cpu host -m 4096 -smp 4 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
  -drive if=pflash,format=raw,file=/storage/vms/cachyos_VARS.fd \
  ...
```

Die Punkte im Detail:

- **`readonly=on`** beim CODE-pflash ist Pflicht — die Datei gehört root und wird
  geteilt; ohne `readonly=on` scheitert der Start oder du beschädigst die
  gemeinsame Vorlage.
- Die **VARS-Kopie** liegt im VM-Verzeichnis (`VM_DIR`, hier `/storage/vms`) neben
  dem Disk-Image. Sie ist klein (wenige hundert KiB), aber sie gehört untrennbar zu
  dieser einen VM — beim Aufräumen der VM mitlöschen.
- **`format=raw`** für beide: OVMF-Flash ist ein rohes Image, kein qcow2.
- Die **Reihenfolge zählt**: Der erste pflash-Eintrag wird zum unteren
  Flash-Bereich (Code), der zweite zum oberen (Variablen). Vertauscht startet die
  Firmware nicht.

Der Lern-Runner nimmt dir das ab. Mit `--uefi` kopiert `run-iso.sh` bzw.
`run-vm.sh` die VARS-Vorlage beim ersten Lauf selbst nach `VM_DIR` (falls noch nicht
vorhanden) und setzt beide pflash-Flags korrekt — du musst die `cp`-Zeile oben nicht
von Hand tippen. Die rohe Form steht hier nur, damit du siehst, was unter der Haube
passiert; die Bausteine dahinter (q35, `-cpu host`, virtio) erklärt
[Kapitel 02](02-erstes-iso-booten.md).

## Secure Boot

Secure Boot ist eine Funktion der UEFI-Firmware: Sie führt einen Bootloader oder
Kernel nur aus, wenn dessen Signatur gegen einen in der Firmware **eingetragenen
Schlüssel** (die „db", verkettet über KEK auf den Platform Key) verifizierbar ist.
Damit verhindert die Firmware, dass unsignierter Code vor dem Betriebssystem
startet (Bootkits). „Eingetragen" ist hier wörtlich zu nehmen: Die Schlüssel liegen
im **VARS**-Speicher — also genau in der pro-VM beschreibbaren Datei von oben. Eine
frische `OVMF_VARS_4M.fd` ist leer, hat also keine Schlüssel und damit kein
funktionierendes Secure Boot.

Für Secure Boot brauchst du daher **zwei** Dinge statt der Standard-OVMF:

1. eine **Secure-Boot-fähige Code-Variante**, die die Verifikation überhaupt
   durchführt und SMM verlangt;
2. einen **VARS-Speicher mit bereits eingetragenen Schlüsseln** (Microsoft- und
   Distributions-Zertifikate), damit gängige signierte Bootloader (shim, GRUB,
   systemd-boot) auch akzeptiert werden.

Debian liefert beides mit dem `ovmf`-Paket:

```bash
/usr/share/OVMF/OVMF_CODE_4M.secboot.fd   # Code mit Secure-Boot-Verifikation (SMM)
/usr/share/OVMF/OVMF_VARS_4M.ms.fd        # VARS mit eingetragenen MS-Schluesseln
```

Roh kombiniert: `OVMF_CODE_4M.secboot.fd` als read-only CODE-pflash, und eine
**Kopie** von `OVMF_VARS_4M.ms.fd` (nicht der leeren `OVMF_VARS_4M.fd`!) als
beschreibbarer VARS-pflash. Die leere VARS-Vorlage gehört zum Standard-OVMF ohne
Secure Boot; die `.ms`-Vorlage zur Secure-Boot-Variante mit eingetragenen
Schlüsseln. Verwechselt man die beiden, bootet entweder Secure Boot „aktiv, aber
ohne Schlüssel" (nichts startet) oder gar nicht.

### Firmware-Deskriptoren: warum libvirt das einfacher macht

Sich diese Datei-Paare zu merken, ist fehleranfällig. Deshalb liefert das
`ovmf`-Paket **JSON-Firmware-Deskriptoren** unter `/usr/share/qemu/firmware/`. Jede
Datei beschreibt eine Firmware-Variante — welche `CODE`- und `nvram-template`-Datei
zusammengehören und welche Eigenschaften sie hat (`secure-boot`, `enrolled-keys`,
`requires-smm`):

```bash
/usr/share/qemu/firmware/60-edk2-x86_64.json                 # UEFI, kein Secure Boot
/usr/share/qemu/firmware/50-edk2-x86_64-secure.json          # Secure Boot, leere Keys
/usr/share/qemu/firmware/40-edk2-x86_64-secure-enrolled.json # Secure Boot + MS-Keys
```

libvirt liest diese Deskriptoren und kann sich die passende Firmware selbst
**aussuchen**, wenn du ihr nur sagst, *welche Eigenschaften* du willst. Statt
Pfade fest zu verdrahten, beschreibst du in der Domain-XML das Ziel — und libvirt
wählt aus, kopiert die VARS-Vorlage in den pro-VM-NVRAM und setzt die pflash-Flags.
Genau deshalb ist UEFI über libvirt deutlich angenehmer als roh.

## `--boot uefi` in libvirt

In `virt-install` (siehe [Kapitel 07](07-libvirt-virt-install.md)) reicht in den
meisten Fällen ein einziges Flag:

```bash
virt-install --connect qemu:///system --boot uefi ...
```

`--boot uefi` weist libvirt an, über die Firmware-Deskriptoren eine UEFI-Variante
zu wählen und den pro-VM-NVRAM automatisch aus der Vorlage anzulegen. Die
resultierende Domain-XML enthält dann ein `<loader>`-Element (der CODE-pflash,
read-only) und ein `<nvram>`-Element (die beschreibbare VARS-Kopie, die libvirt
unter `/var/lib/libvirt/qemu/nvram/<vmname>_VARS.fd` ablegt). Willst du
**ausdrücklich Secure Boot mit eingetragenen Schlüsseln**, kannst du das in der
XML über die Loader-Attribute `secure='yes'` und passende Firmware-Features
verlangen; für unsere Lern-VMs genügt das schlichte `--boot uefi`, weil weder Kali
noch CachyOS Secure Boot zwingend erfordern.

Merke fürs Aufräumen: Weil libvirt einen pro-VM-NVRAM anlegt, gehört beim
endgültigen Entfernen einer VM das Flag `--nvram` zu `virsh undefine` dazu (mehr
dazu in [Kapitel 12](12-betrieb-und-wartung.md)), sonst bleibt die VARS-Datei
verwaist liegen.

## TPM 2.0 über swtpm

Ein **TPM** (Trusted Platform Module) ist ein kleiner Krypto-Coprozessor. Er
erzeugt und speichert Schlüssel, die das OS nie im Klartext zu sehen bekommt, und
führt **PCRs** (Platform Configuration Registers) — Messwerte über den Boot-Stack.
Daraus folgen die praktischen Einsatzzwecke:

- **Windows 11** verlangt TPM 2.0 (und Secure Boot) als Installationsvoraussetzung.
- **LUKS-Bindung**: Eine verschlüsselte Linux-Platte lässt sich so an das TPM
  binden, dass der Schlüssel nur bei **unverändertem** Boot-Zustand freigegeben
  wird (`systemd-cryptenrol`/Clevis gegen die PCRs) — die Platte schließt nur auf,
  wenn niemand am Boot-Stack manipuliert hat.
- **Lernen**: TPM-gebundene Verschlüsselung und Measured Boot gefahrlos in einer VM
  durchspielen, ohne am Host-TPM zu hantieren.

Eine VM hat kein physisches TPM. Hier kommt **swtpm** ins Spiel: ein
Software-TPM-Emulator. QEMU startet einen swtpm-Prozess, der ein vollständiges
TPM 2.0 nachbildet, und reicht es als emuliertes Gerät in den Gast. Auf diesem Host
ist `swtpm` 0.7.1 samt `swtpm-tools` installiert (`/usr/bin/swtpm`,
`/usr/bin/swtpm_setup`) — die Emulation steht also bereit.

Über libvirt brauchst du den swtpm-Prozess nicht selbst zu starten: `virt-install`
nimmt das TPM als ein Flag, und libvirt verwaltet den swtpm-Prozess und seinen
persistenten Zustand pro VM:

```bash
virt-install --connect qemu:///system \
  --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb ...
```

Die drei Teile bedeuten:

- **`backend.type=emulator`** — swtpm statt eines durchgereichten Host-TPM
  (Passthrough eines echten TPM wollen wir auf einem Lern-/Laptop-Host nicht).
- **`backend.version=2.0`** — TPM 2.0, nicht das alte 1.2 (Windows 11 und moderne
  LUKS-Bindung brauchen 2.0).
- **`model=tpm-crb`** — das CRB-Schnittstellenmodell (Command Response Buffer), die
  moderne Variante, die x86-Gäste erwarten.

libvirt legt für den TPM-Zustand pro VM ein eigenes Verzeichnis an
(`/var/lib/libvirt/swtpm/…`); auch das räumt `virsh undefine --nvram` bzw. das
vollständige Entfernen der VM mit auf.

## Zusammenspiel: was unsere VMs nutzen

- **CachyOS** ([Kapitel 10](10-cachyos-vm.md)) bekommt **UEFI + swtpm TPM 2.0** als
  Daily-Driver — moderne Firmware, ein TPM zum Üben von LUKS-Bindung und für die
  Vollständigkeit eines „echten" Rechners.
- **Kali** ([Kapitel 09](09-kali-vm-sicher.md)) bootet ebenfalls per UEFI, braucht
  aber kein TPM; dort steht Isolation im Vordergrund.

In beiden Fällen kümmern sich die Installations-Skripte um die korrekten Flags —
du musst weder die pflash-Reihenfolge noch den swtpm-Prozess von Hand setzen.

## Das Skript dazu

Das TPM-2.0-Gerät und die UEFI-Firmware setzt das CachyOS-Installations-Rezept
automatisch: `install-cachyos.sh` ruft `virt-install` mit `--boot uefi` und genau
dem oben gezeigten `--tpm backend.type=emulator,backend.version=2.0,model=tpm-crb`
auf. So legst du die CachyOS-VM mit UEFI und emuliertem TPM 2.0 an:

```bash
./scripts/install-cachyos.sh --name cachyos --ram 4096 --cpus 4 --disk-size 60G
```

Wenn du UEFI ohne libvirt — also roh — ausprobieren willst, um die pflash-Logik
mit eigenen Augen zu sehen, bootet der Lern-Runner ein ISO mit der `--uefi`-Option
und legt die beschreibbare VARS-Kopie selbst an:

```bash
./scripts/run-iso.sh /storage/vms/iso/cachyos.iso --uefi --display gtk
```

Wie aus diesen Flags ein dauerhaft definierter Gast wird (`--boot uefi`, `--tpm …`
und die Abbildung roher pflash-Flags auf das libvirt-`<loader>`/`<nvram>`-Modell),
steht in [Kapitel 07](07-libvirt-virt-install.md); die konkrete CachyOS-VM samt
TPM-Einsatz in [Kapitel 10](10-cachyos-vm.md).
