# Die CachyOS-VM

## Warum es zählt

Kali ([Kapitel 09](09-kali-vm-sicher.md)) ist ein Werkzeug, das du wegwirfst und neu aufsetzt. CachyOS ist das Gegenteil: ein vollwertiger, dauerhafter Daily-Driver-Gast, der sich anfühlen soll wie dein Debian-Host — gleiche Dotfiles, gleiche CLI-Tools, nur eben Arch-basiert und auf Tempo getrimmt. Damit ist diese VM dein Spielfeld für alles, was du auf dem Host nicht riskieren willst: ein Rolling-Release ausreizen, aggressive Compiler-Flags ausprobieren, eine zweite Desktop-Umgebung fahren. Das funktioniert aber nur, wenn du die zwei Eigenheiten von CachyOS verstehst, bevor du sie aktivierst: Es ist **rolling** (keine Versionssprünge, sondern ein stetiger Strom — `pacman` ist nie „fertig"), und es ist **performance-orientiert** (eigene Repos mit `x86-64-v3`/`v4`-Binaries, BORE-Scheduler). Beides macht die VM schnell und modern, beides bestraft aber Schludrigkeit beim Update. Das ist exakt die Disziplin aus deinem `debian-admin-runbook`, Kapitel 09 — hier in einer VM, wo ein Fehltritt nur einen Snapshot zurück kostet, nicht den Arbeitsrechner.

## CachyOS in einem Absatz

CachyOS ist Arch Linux mit drei Verschiebungen: vorkompilierte Pakete für moderne CPUs (`x86-64-v3` und auf passender Hardware `x86-64-v4` statt des Arch-Baselines `x86-64`), der **BORE**-Scheduler (Burst-Oriented Response Enhancer) für Desktop-Reaktivität, und der **Calamares**-Installer statt des nackten Arch-`pacstrap`. Darunter ist es weiterhin Arch: `pacman` als Paketmanager, AUR verfügbar, rolling, kein festes Release. Alles, was du über Arch-Pflege weißt — und was in deinem Runbook-Kapitel 09 steht — gilt eins zu eins. CachyOS nimmt dir nur die Installation ab und liefert schnellere Binaries.

### Was aus deinem Runbook-Kapitel 09 hier weitergilt

Diese VM ist kein Anlass, die Arch-Disziplin zu vergessen — sie ist der Ort, sie risikoarm zu üben:

- **`x86-64-v3`/`v4`**: Die CachyOS-Repos liefern Binaries für moderne Befehlssatz-Erweiterungen. In der VM bekommt der Gast die Host-CPU-Features durchgereicht (`--cpu host-passthrough`, siehe [Kapitel 07](07-libvirt-virt-install.md)), also stehen `v3` und je nach AMD-Generation auch `v4` zur Verfügung. Heißt: Die schnellen Repos funktionieren in der VM genauso wie auf Blech. Verlässt du dich aber je auf `v4`, prüfe im Gast einmal `/lib/ld-linux-x86-64.so.2 --help | grep supported` — „verify before trust" statt annehmen.
- **BORE-Scheduler**: Kommt im `linux-cachyos`-Kernel mit. Für einen Desktop-Gast ist das der richtige Default; du musst nichts tun außer ihn nicht durch einen Stock-Kernel zu ersetzen.
- **pacman-Disziplin — niemals partial upgrade**: Die eine Arch-Regel, die alles entscheidet. **Nie** `pacman -Sy paket` (synchronisiert die Paketdatenbank, installiert aber gegen einen veralteten Systemstand → zerbrochene Abhängigkeiten). Immer `pacman -Syu` als Ganzes, dann installieren. In einer Rolling-VM, die du nur sporadisch hochfährst, ist das die häufigste Selbstverletzung. Genau deshalb: vor dem ersten `-Syu` nach längerer Pause einen Snapshot.
- **`linux-lts` als Fallback**: Installiere `linux-lts` zusätzlich zum CachyOS-Kernel und trage ihn als zweiten UEFI-Boot-Eintrag ein. Wenn ein Rolling-Kernel-Update den Gast nicht mehr booten lässt, hast du einen Weg zurück, ohne sofort zum Snapshot greifen zu müssen. In der VM bootest du über OVMF/UEFI ([Kapitel 06](06-uefi-secureboot-tpm.md)), der Bootloader-Eintrag verhält sich wie auf echter Hardware.
- **snapper**: Auf dem Host ist `snapper` deine btrfs-Versicherung gegen ein kaputtes Update. In der VM hast du **zwei Ebenen**, und du solltest sie nicht verwechseln:
  - *Im Gast*: btrfs-Subvolumes + snapper, falls du CachyOS auf btrfs installierst. Schützt vor schlechten Paket-Updates aus Sicht des Gasts.
  - *Auf dem Host*: libvirt-/qcow2-Snapshots der ganzen VM ([Kapitel 08](08-snapshots-backups.md)). Schützt vor allem — inklusive eines Gasts, der sich gar nicht mehr bootet.
  
  Für das Üben reicht die Host-Ebene und ist einfacher: ein Snapshot der ganzen VM vor jedem riskanten Eingriff, zurückrollen mit `snapshot.sh revert`. Snapper im Gast ist die realitätsnahe Übung für deinen echten Host — beides ist legitim, nur halte auseinander, welche Ebene du gerade nutzt.

## Die VM-Ausstattung

Die CachyOS-VM ist der **Daily-Driver-Fall**, das Gegenstück zur abgeschotteten Kali-VM. Entsprechend sind die Defaults auf Komfort und Tempo gestellt, nicht auf Isolation:

| Aspekt | Wahl | Warum |
|---|---|---|
| Firmware | UEFI (OVMF) + **swtpm TPM 2.0** | CachyOS bootet als UEFI sauber; TPM 2.0 ([Kapitel 06](06-uefi-secureboot-tpm.md)) für LUKS-Bindung und um das Zusammenspiel zu lernen. Host hat OVMF 2025.02 und swtpm 0.7.1 fertig installiert. |
| Bus für Disk/Netz/Eingabe | **virtio überall** | Paravirtualisiert statt emuliert ([Kapitel 00](00-mentales-modell.md)) — deutlich schneller als emulierte Geräte. |
| Grafik | **virtio-gpu + virgl (3D)** | OpenGL-3D über SPICE/GTK ([Kapitel 05](05-grafik-und-desktop.md)). Bei *einer* NVIDIA-GPU im Host ist echtes GPU-Passthrough nicht praktikabel — virgl ist hier die richtige Antwort. |
| Netz | **NAT** (Netz `default`, `virbr0`) | Daily-Driver braucht Internet wie der Host. Anders als Kali läuft CachyOS bewusst am NAT-Netz ([Kapitel 04](04-netzwerk.md)), nicht isoliert. |
| Disk | qcow2 in `VM_DIR` (`/storage/vms`) | Thin-provisioned, snapshot-fähig ([Kapitel 03](03-disk-images-qcow2.md)). `make-disk.sh` setzt auf btrfs automatisch `chattr +C`, damit qcow2 nicht ins btrfs-Doppel-CoW läuft. |
| RAM | 4096 MB Default (`VM_RAM_MB`) | Der Host hat nur 15 GiB. 4 GiB sind sicher; fahre nicht gleichzeitig die Kali- und die CachyOS-VM auf je 6 GiB. |
| Shared Folder | optional virtiofs → `/storage/workspace01` | Schneller Host↔Gast-Dateiaustausch, siehe unten. |

Diese Defaults steckt alle das Skript `install-cachyos.sh`, du musst die rohen Flags nicht selbst zusammensetzen — die rohe `qemu-system-x86_64`-CLI hast du in den [Kapiteln 02](02-erstes-iso-booten.md), [05](05-grafik-und-desktop.md) und [06](06-uefi-secureboot-tpm.md) bewusst durchgearbeitet, damit du verstehst, *was* libvirt hier für dich verdrahtet.

## Der Calamares-Installer

CachyOS bootet das Live-ISO in eine Desktop-Umgebung und startet **Calamares**, einen grafischen Installer (kein Arch-`pacstrap` von Hand). Das ist der bequeme Teil — du klickst dich durch Sprache, Tastatur, Zeitzone, Partitionierung und Benutzer. Zwei Punkte, die für *diese* VM zählen:

- **Partitionierung / Dateisystem**: Wählst du im Installer **btrfs**, kannst du im Gast snapper nutzen (siehe oben). Das ist die empfehlenswerte Wahl, wenn du die Host-Realität nachstellen willst. Achte darauf, dass Calamares eine EFI-System-Partition anlegt — du bootest als UEFI, das verlangt eine ESP.
- **Festplattenverschlüsselung (LUKS)**: Calamares bietet LUKS optional an. In Verbindung mit dem emulierten TPM 2.0 dieser VM kannst du das Entsperren an den TPM binden und so das Zusammenspiel aus [Kapitel 06](06-uefi-secureboot-tpm.md) gefahrlos durchspielen.

Die Installation läuft, während die VM von der ISO bootet; `install-cachyos.sh` hängt die ISO als CD-ROM ein und legt die qcow2-Zieldisk an, in die Calamares schreibt. Nach Abschluss fährst du herunter und startest fortan von der Disk.

## Der virtiofs-Shared-Folder (optional)

Anders als bei Kali, wo ein Host-Mount ein Sicherheitsleck wäre, ist beim CachyOS-Daily-Driver ein gemeinsamer Ordner sinnvoll. **virtiofs** ist der schnelle, moderne Weg dafür (kein Netz-Protokoll wie NFS/Samba, sondern direkter Speicherzugriff). Drei Dinge musst du wissen:

1. **`virtiofsd` ist auf dem Host noch nicht installiert.** Vorher einmalig:
   ```bash
   sudo apt install virtiofsd
   ```
2. **virtiofs braucht geteilten Speicher.** Das Skript setzt deshalb zusätzlich zur Filesystem-Definition ein `--memorybacking access.mode=shared,source.type=memfd` — ohne das funktioniert virtiofs nicht. `install-cachyos.sh` erledigt das, wenn du `--share` mitgibst.
3. **Im Gast einhängen.** virtiofs erscheint als eigener Mount-Typ. Mit dem im Skript vergebenen Tag `workspace`:
   ```bash
   sudo mount -t virtiofs workspace /mnt/workspace
   ```
   Für dauerhaftes Einhängen ein `fstab`-Eintrag `workspace /mnt/workspace virtiofs defaults 0 0`.

Als Host-Verzeichnis bietet sich `/storage/workspace01` an — auf derselben großen btrfs-Platte wie `VM_DIR`, getrennt von den Disk-Images. Über genau diesen virtiofs-Mount kannst du später auch deine Dotfiles in den Gast bringen, ohne git zu bemühen ([Kapitel 11](11-wie-zuhause-provisioning.md), `provision-guest.sh --dotfiles-path`).

## Erster sicherer Ablauf

Der empfohlene Weg von null zur laufenden, gepflegten CachyOS-VM:

```bash
# 1. ISO laden und verifizieren (Verify before trust)
./scripts/download-isos.sh cachyos

# 2. VM installieren: UEFI + TPM 2.0, virtio, virgl, NAT, qcow2
./scripts/install-cachyos.sh --name cachyos --ram 4096 --cpus 4 --disk-size 60G

# 3. Im Calamares-Installer durchklicken (btrfs + optional LUKS), dann herunterfahren

# 4. Sauberen Ausgangspunkt sichern, BEVOR du am Rolling-System schraubst
./scripts/snapshot.sh create cachyos clean
```

Ab da gilt die Rolling-Hygiene: vor jedem `pacman -Syu` nach längerer Pause, vor jedem AUR-Bau, vor jedem Kernel-Wechsel einen Snapshot — und bei einem kaputten Update zurückrollen:

```bash
./scripts/snapshot.sh create cachyos vor-update
# ... im Gast: sudo pacman -Syu ...   (NIEMALS pacman -Sy <paket> allein)
# falls etwas bricht:
./scripts/snapshot.sh revert cachyos vor-update
```

Mit Shared-Folder zu `/storage/workspace01` (vorher `virtiofsd` installieren):

```bash
./scripts/install-cachyos.sh --name cachyos --disk-size 60G --share /storage/workspace01
```

## Das Skript dazu

Das Rezept für diese VM ist `install-cachyos.sh`. Es ruft `virt-install` gegen `qemu:///system` (`LIBVIRT_URI`) auf und verdrahtet alle oben genannten Defaults: `--os-variant archlinux`, UEFI-Boot, swtpm-TPM 2.0 (`tpm-crb`), virtio für Disk und Netz, SPICE mit virgl-3D, NAT-Netz (`NET_DEFAULT`) und optional den virtiofs-Shared-Folder. Du musst keine rohen Flags setzen.

```bash
# Standard-Daily-Driver: 60 GiB Disk, NAT, UEFI+TPM, virgl
./scripts/install-cachyos.sh --name cachyos --ram 4096 --cpus 4 --disk-size 60G

# mit eigenem ISO-Pfad und Shared-Folder
./scripts/install-cachyos.sh --name cachyos --disk-size 60G \
  --iso /storage/vms/iso/cachyos.iso --share /storage/workspace01
```

Snapshots verwaltest du mit `snapshot.sh` — die libvirt-Ebene aus [Kapitel 08](08-snapshots-backups.md):

```bash
./scripts/snapshot.sh create cachyos clean
./scripts/snapshot.sh list   cachyos
./scripts/snapshot.sh revert cachyos clean
```

Wie du den Gast danach so einrichtest, dass er sich anfühlt wie dein Debian-Host (Dotfiles, CLI-Toolchain, Gast-Agenten — `pacman` statt `apt`), steht in [Kapitel 11](11-wie-zuhause-provisioning.md). Den laufenden Betrieb — Autostart, Aufräumen, RAM-Budget — behandelt [Kapitel 12](12-betrieb-und-wartung.md).
