# qemu-lernen

Ein progressives Tutorial, das QEMU vom mentalen Modell bis zum sicheren
Dauerbetrieb erklaert. Erst die rohe `qemu-system-x86_64`-CLI (damit du die
Bausteine wirklich verstehst), dann libvirt (fuer dauerhaften, sicheren
Betrieb). Endziel: eine **Kali-Linux-VM** und eine **CachyOS-VM** sicher mit
grafischer Oberflaeche betreiben, eingerichtet wie der Debian-Host (gleiche
Dotfiles, gleiche CLI-Toolchain).

Die Kapitel liegen in [`chapters/`](chapters/), die ausfuehrbaren Rezepte in
[`scripts/`](scripts/). Jedes Kapitel endet mit dem Skript, das den Stoff in
einen sofort nutzbaren Aufruf giesst.

## Prinzipien

Abgeleitet aus den Maximen des `debian-admin-runbook`, auf VMs gemuenzt.

1. **Verify before trust.** Ein Installations-ISO ist nur vertrauenswuerdig,
   wenn Pruefsumme und (wo moeglich) GPG-Signatur stimmen. `download-isos.sh`
   verifiziert per Default; die Verifikation ist Pflicht, nicht Kosmetik.
2. **Snapshot vor Risiko.** Vor jeder riskanten Aenderung am Gast ein Snapshot.
   Ein Snapshot ist kein Backup, aber er macht den naechsten Schritt
   umkehrbar — und Umkehrbarkeit ist hier die Regel, nicht die Ausnahme.
3. **Reversible beats permanent.** Experimente laufen auf wegwerfbaren
   CoW-Overlays (qcow2-Backing-Files) ueber einer sauberen Basis. Kaputt
   gemacht, Overlay weg, Basis steht.
4. **Isolation fuer Kali.** Die offensive Distro laeuft per Default im
   isolierten Netz (`forward mode none`), nicht im NAT. Internet bekommt sie
   nur im kurzen, bewussten Update-Fenster — danach zurueck in die Isolation.
5. **Erst verstehen, dann automatisieren.** Lerne die rohe QEMU-CLI, bevor du
   libvirt benutzt. Wer die Flags kennt, liest die libvirt-XML als das, was sie
   ist: dieselben Flags, nur persistent verwaltet.

## Schnellstart

```bash
# 0. Konfiguration anlegen (einmalig) und Host pruefen.
cp config.env.example config.env
./scripts/00-preflight.sh

# 1. ISO laden und verifizieren (Pruefsumme + GPG, wo moeglich).
./scripts/download-isos.sh cachyos

# 2. Disk-Image anlegen (qcow2, auf btrfs automatisch mit chattr +C).
./scripts/make-disk.sh cachyos 60G

# 3. Das ISO live mit roher QEMU-CLI booten -- zum Verstehen der Bausteine.
./scripts/run-iso.sh /storage/vms/iso/cachyos.iso --uefi --display gtk

# 4. Fuer den Dauerbetrieb sauber via libvirt installieren.
./scripts/install-cachyos.sh --name cachyos --ram 4096 --cpus 4 --disk-size 60G

# Kali bekommt zuerst sein abgeschottetes Netz, dann die Installation.
./scripts/net-isolated.sh create
./scripts/download-isos.sh kali
./scripts/install-kali.sh --name kali --net isolated
```

## Lernpfad

Die Kapitel bauen aufeinander auf. Lies sie der Reihe nach, oder spring per
Kernfrage dorthin, wo es klemmt.

| # | Kapitel | Kernfrage |
|---|---|---|
| 00 | [Mentales Modell: QEMU, KVM, libvirt, virt-manager](chapters/00-mentales-modell.md) | Wer macht was — und warum erst die rohe CLI, dann libvirt? |
| 01 | [Host-Voraussetzungen pruefen](chapters/01-host-voraussetzungen.md) | Was braucht QEMU/KVM auf Debian 13, und ist mein Host bereit? |
| 02 | [Erstes Lebenszeichen: ein ISO mit roher QEMU-CLI booten](chapters/02-erstes-iso-booten.md) | Was bedeutet jede einzelne Flag, die eine VM zum Booten bringt? |
| 03 | [Disk-Images verstehen: qcow2, Backing-Files, Snapshots](chapters/03-disk-images-qcow2.md) | Wie speichere ich Gast-Disks platzsparend und umkehrbar — und was ist das btrfs-CoW-Problem? |
| 04 | [Netzwerk: user-mode, NAT, isoliert](chapters/04-netzwerk.md) | Was kann der Gast vom Host und vom Netz aus erreichen — und wie schotte ich ihn ab? |
| 05 | [Grafik & Desktop: SPICE, virtio-gpu, Clipboard](chapters/05-grafik-und-desktop.md) | Wie bekomme ich beschleunigte Grafik und Clipboard ohne GPU-Passthrough? |
| 06 | [UEFI, Secure Boot und TPM](chapters/06-uefi-secureboot-tpm.md) | Wie boote ich per UEFI, und wozu brauche ich ein emuliertes TPM 2.0? |
| 07 | [Von der Hand zu libvirt: virt-install, virsh, virt-manager](chapters/07-libvirt-virt-install.md) | Wie wird aus einer rohen QEMU-Zeile eine persistente, verwaltete VM? |
| 08 | [Snapshots & Backups](chapters/08-snapshots-backups.md) | Wie mache ich riskante Schritte umkehrbar — und warum ist ein Snapshot kein Backup? |
| 09 | [Die Kali-VM sicher betreiben](chapters/09-kali-vm-sicher.md) | Wie betreibe ich eine offensive Distro, ohne mir den Host zu verseuchen? |
| 10 | [Die CachyOS-VM](chapters/10-cachyos-vm.md) | Wie richte ich einen rollenden Arch-Daily-Driver mit UEFI, TPM und 3D ein? |
| 11 | [Wie zuhause: Dotfiles & Toolchain in den Gast](chapters/11-wie-zuhause-provisioning.md) | Wie fuehlt sich der Gast an wie mein Debian-Host — ueber apt und pacman hinweg? |
| 12 | [Betrieb & Wartung](chapters/12-betrieb-und-wartung.md) | Wie halte ich mehrere VMs auf 15 GiB RAM sauber und gewartet im Lauf? |

## Skripte

Alle Skripte sourcen [`scripts/lib/common.sh`](scripts/lib/common.sh) und lesen
ihre Konfiguration aus `config.env`. Die genauen Aufrufe stehen jeweils am Ende
des zugehoerigen Kapitels.

| Skript | Zweck |
|---|---|
| [`scripts/lib/common.sh`](scripts/lib/common.sh) | Geteilte Bibliothek: Logging, Prompts, Capability-Checks, zentrale Config. Wird gesourct, nie ausgefuehrt. |
| [`scripts/00-preflight.sh`](scripts/00-preflight.sh) | Read-only Host-Check: CPU-Virtualisierung, `/dev/kvm`, Gruppen, Pakete, libvirtd, default-Netz, freier RAM/Platz, nested virt. |
| [`scripts/download-isos.sh`](scripts/download-isos.sh) | Laedt das Kali- bzw. CachyOS-ISO nach `ISO_DIR` und verifiziert es (sha256 + GPG, wo moeglich). |
| [`scripts/make-disk.sh`](scripts/make-disk.sh) | Erstellt ein qcow2- (oder raw-) Image in `VM_DIR`; setzt auf btrfs automatisch `chattr +C`, optional CoW-Overlay ueber ein Backing-File. |
| [`scripts/run-iso.sh`](scripts/run-iso.sh) | Bootet ein ISO live mit roher `qemu-system-x86_64` — der Lern-Runner fuer KVM, virtio, SPICE/GTK und UEFI. |
| [`scripts/run-vm.sh`](scripts/run-vm.sh) | Bootet eine installierte Disk mit rohem QEMU und guten virtio-/SPICE-/UEFI-Defaults. |
| [`scripts/net-isolated.sh`](scripts/net-isolated.sh) | Verwaltet das isolierte libvirt-Netz (`forward mode none`) fuer Kali. |
| [`scripts/install-kali.sh`](scripts/install-kali.sh) | virt-install-Rezept fuer Kali: UEFI, virtio, SPICE+virtio-gpu, isoliertes Netz per Default. |
| [`scripts/install-cachyos.sh`](scripts/install-cachyos.sh) | virt-install-Rezept fuer CachyOS: UEFI + swtpm TPM 2.0, virtio, virgl-3D, NAT, optional virtiofs-Shared-Folder. |
| [`scripts/snapshot.sh`](scripts/snapshot.sh) | virsh-Wrapper fuer Snapshots: create, list, revert, delete. |
| [`scripts/provision-guest.sh`](scripts/provision-guest.sh) | **Im Gast ausfuehren.** Erkennt apt vs pacman, installiert die CLI-Toolchain + Gast-Agenten und holt die Dotfiles in den Gast. |

## Host-Annahmen

Die Skripte und Kapitel sind auf diesen Host hin geschrieben. Auf abweichender
Hardware passt du `config.env` an.

- **OS:** Debian 13 „trixie" (13.5), Kernel 6.12, GNOME auf Wayland.
- **CPU:** AMD mit AMD-V (`svm`), 16 Kerne, nested virt moeglich.
- **RAM:** 15 GiB gesamt — knapp. 4 GiB pro VM sind sicher; zwei grosse VMs
  gleichzeitig wird eng, denn der Host selbst braucht ~3–4 GiB.
- **GPU:** eine einzige NVIDIA RTX 2070 SUPER. Echtes GPU-Passthrough ist daher
  nicht praktikabel; Grafik laeuft ueber **virtio-gpu + virgl** (3D via OpenGL)
  per SPICE/GTK.
- **Storage:** Disk-Images nach `/storage/vms` (3.6 TB btrfs). `/home` (NVMe)
  ist mit ~290 GB schneller, falls eine VM Tempo braucht.
- **Vorinstalliert:** QEMU 10.0.8, libvirt 11.3.0, OVMF 2025.02, swtpm 0.7.1,
  SPICE-Clients. Du bist in den Gruppen `kvm` und `libvirt` und sprichst
  System-libvirt (`qemu:///system`) an — also **kein sudo** fuer
  virsh/virt-install. `virtiofsd` ist nicht installiert (fuer Shared Folders
  erst `sudo apt install virtiofsd`).

## Sicherheit

- **Kali isolieren.** Kali ist eine offensive Distro und laeuft per Default im
  isolierten Netz (`forward mode none`), erreicht also weder Host noch LAN noch
  Internet. Lege es vor der Installation an
  ([`net-isolated.sh create`](scripts/net-isolated.sh)). Internet gibt es nur im
  kurzen, bewussten Update-Fenster, danach zurueck in die Isolation.
- **Snapshot vor Risiko.** Vor jeder Uebung oder riskanten Aenderung ein
  Snapshot ([`snapshot.sh create VM clean`](scripts/snapshot.sh)). Ein Snapshot
  ist kein Backup — fuer echte Sicherung die VM stoppen und das Image kopieren.
- **Keine gedankenlose Bruecke zum Host.** Bei Kali kein automatisches
  Clipboard, keine Shared Folders, keine Host-Mounts, nicht als root arbeiten.
  Mehr dazu in [Kapitel 09](chapters/09-kali-vm-sicher.md).

## Konfiguration

Vor dem ersten Lauf die Konfiguration anlegen:

```bash
cp config.env.example config.env
```

`config.env` steht in `.gitignore` — maschinen-spezifische Pfade gehoeren nicht
ins Repo, genauso wenig wie `~/.bashrc.d/99-local.sh` in den Dotfiles. Was du
dort nicht setzt, fuellt `scripts/lib/common.sh` mit sinnvollen Defaults auf;
eine echte Umgebungsvariable schlaegt die Datei (`VM_RAM_MB=8192 ./scripts/run-vm.sh ...`).
