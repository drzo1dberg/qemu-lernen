# Host-Voraussetzungen prüfen

**Warum es zählt:** Virtualisierung scheitert selten spektakulär, sie scheitert leise und langsam. Fehlt die KVM-Beschleunigung, läuft die VM trotzdem an — nur eben rein emuliert, zehn- bis fünfzigmal langsamer, und niemand bekommt eine Fehlermeldung. Fehlt die Gruppenmitgliedschaft, klappt der erste Test als root noch, der erste Lauf als normaler Nutzer dann nicht mehr. Fehlt ein Paket, merkst du es erst mitten in der Installation der Gast-VM. Darum steht am Anfang ein vollständiger, lesender Host-Check: erst die Bestandsaufnahme, dann die Praxis. Verify before trust — eine VM gilt erst als startklar, wenn der Host das beweisbar hergibt, nicht weil „sollte passen".

Dieses Kapitel klärt, was QEMU/KVM auf einem Debian-13-Host braucht, und wie du es überprüfst. Es baut auf dem [mentalen Modell aus Kapitel 00](00-mentales-modell.md) auf: dort die Schichten (QEMU als Virtualisierer, KVM als Kernel-Beschleunigung, libvirt als Verwaltung), hier die konkreten Bausteine, die jede dieser Schichten auf dem Host voraussetzt.

## Die vier Pfeiler

Damit eine VM schnell und ohne Reibung startet, müssen vier Dinge zusammenkommen. Jeder Pfeiler ist eine Ja/Nein-Frage, jeder ist einzeln prüfbar.

1. **CPU-Virtualisierung im Kernel aktiv** — die Hardware-Erweiterung, auf der KVM aufsetzt.
2. **`/dev/kvm` vorhanden und beschreibbar** — das Gerät, über das QEMU die Beschleunigung anspricht.
3. **Die richtigen Pakete installiert** — QEMU, libvirt, die Firmware, die Anzeige.
4. **Gruppenmitgliedschaft** — `kvm` und `libvirt`, damit der Betrieb ohne `sudo` läuft.

### 1. CPU-Virtualisierung (AMD-V / svm)

KVM ist nur die Kernel-Klammer um eine Hardware-Funktion der CPU. Bei AMD heißt sie **AMD-V** und meldet sich als CPU-Flag `svm`, bei Intel ist es VT-x mit dem Flag `vmx`. Ohne dieses Flag gibt es keine echte Beschleunigung.

```bash
# Eines von beiden muss erscheinen: svm (AMD) oder vmx (Intel).
grep -Eo 'svm|vmx' /proc/cpuinfo | sort -u
```

Dieser Host hat eine AMD-CPU mit `svm` (16 Kerne), die Erweiterung ist vorhanden. Erscheint hier nichts, ist die Virtualisierung meist im UEFI/BIOS abgeschaltet (oft „SVM Mode" bzw. „Intel Virtualization Technology") — dann hilft kein Software-Trick, sondern nur das UEFI-Setup.

### 2. /dev/kvm

Die Kernel-Module laden auf Debian automatisch, sobald die CPU sie hergibt. Der sichtbare Beleg ist das Gerät `/dev/kvm`. Existiert es und ist es für dich beschreibbar, ist die Beschleunigung benutzbar.

```bash
ls -l /dev/kvm                              # muss existieren
lsmod | grep -E 'kvm_amd|kvm_intel'         # das passende Modul ist geladen
# Beschreibbar? Wenn das hier "ok" sagt, darf dein Nutzer KVM nutzen.
[ -w /dev/kvm ] && echo ok || echo "nicht beschreibbar -> Gruppe kvm fehlt"
```

Die Schreibrechte auf `/dev/kvm` gehören der Gruppe `kvm` (siehe Pfeiler 4). Ist das Gerät da, aber nicht beschreibbar, fehlt fast immer nur die Gruppenmitgliedschaft, nicht die Beschleunigung selbst.

### 3. Pakete

Debian 13 schnürt die Virtualisierung in mehrere Pakete. Du brauchst nicht alle für den ersten Boot, aber für den Weg bis zur fertigen Kali- und CachyOS-VM (mit Grafik und libvirt-Betrieb) gehören sie alle zusammen.

| Paket | Wofür |
|---|---|
| `qemu-system-x86` | der eigentliche Virtualisierer `qemu-system-x86_64` |
| `qemu-utils` | `qemu-img` für Disk-Images (qcow2, Backing-Files), siehe [Kapitel 03](03-disk-images-qcow2.md) |
| `libvirt-daemon-system` | der libvirt-Daemon für `qemu:///system`, siehe [Kapitel 07](07-libvirt-virt-install.md) |
| `virtinst` | `virt-install`, das Rezept-Werkzeug für neue VMs |
| `virt-manager` | die grafische libvirt-Oberfläche |
| `virt-viewer` | `remote-viewer`/`virt-viewer` für den SPICE-Bildschirm |
| `ovmf` | UEFI-Firmware (OVMF), siehe [Kapitel 06](06-uefi-secureboot-tpm.md) |
| `swtpm`, `swtpm-tools` | emuliertes TPM 2.0 (für CachyOS/Win11-Szenarien) |
| `spice-client-gtk` | SPICE-Anzeige inkl. `spicy`, Clipboard-Unterstützung |
| `virtiofsd` | **optional** — Shared Folder per virtiofs, siehe [Kapitel 10](10-cachyos-vm.md) |

```bash
# Installiert? "ii" in der ersten Spalte heisst: vorhanden und konfiguriert.
dpkg -l qemu-system-x86 qemu-utils libvirt-daemon-system virtinst \
        virt-manager virt-viewer ovmf swtpm swtpm-tools spice-client-gtk \
        2>/dev/null | grep -E '^ii' | awk '{print $2, $3}'
```

Auf diesem Host ist das alles vorhanden: QEMU 10.0.8, libvirt 11.3.0, OVMF 2025.02, swtpm 0.7.1, SPICE-Client. Einzige Ausnahme: **`virtiofsd` ist nicht installiert.** Das ist Absicht und kein Mangel — du brauchst es nur, wenn du der CachyOS-VM einen geteilten Ordner vom Host reichen willst. Wenn es so weit ist, holst du es nach:

```bash
sudo apt install virtiofsd
```

Die libvirtd-Status- und Netz-Prüfung gehört eng dazu, weil libvirt nur dann VMs verwalten kann, wenn der Daemon läuft und das Standardnetz aktiv ist:

```bash
systemctl is-active libvirtd                 # erwartet: active
# Das vorgebaute NAT-Netz "default" muss aktiv sein (Detail in Kapitel 04).
virsh -c qemu:///system net-list --all
```

Das Netz `default` (NAT) ist auf diesem Host aktiv und auf Autostart gestellt. Was die Netze unterscheiden und warum Kali in ein **isoliertes** Netz gehört, steht in [Kapitel 04](04-netzwerk.md).

### 4. Gruppen kvm und libvirt

Hier liegt die häufigste Stolperfalle. QEMU mit KVM braucht Schreibzugriff auf `/dev/kvm` (Gruppe `kvm`), und der bequeme libvirt-Betrieb über `qemu:///system` ohne `sudo` braucht die Gruppe `libvirt`. Beides sind Gruppenmitgliedschaften deines Nutzers.

```bash
# Beide Gruppen muessen erscheinen.
id -nG | tr ' ' '\n' | grep -E '^(kvm|libvirt)$'
```

Auf diesem Host ist der Nutzer bereits in beiden Gruppen — du arbeitest also mit `virsh` und `virt-install` **ohne `sudo`**, und genau das ist gewollt. Die libvirt-Skripte dieses Repos sprechen libvirt deshalb konsequent über `qemu:///system` an, nicht über die Session.

Ein Detail, das oft Zeit kostet: **Gruppenmitgliedschaften greifen erst nach einer neuen Anmeldung.** Wenn du dich gerade erst in eine Gruppe aufgenommen hast —

```bash
sudo usermod -aG kvm,libvirt "$USER"
```

— dann gilt das nicht in der laufenden Shell und nicht in der laufenden Desktop-Sitzung. Ab- und wieder anmelden (bei einer GNOME-Sitzung am sichersten ein voller Re-Login), dann prüft `id -nG` die neue Lage. „Verify before trust": die Mitgliedschaft zählt erst, wenn `id` sie zeigt, nicht weil `usermod` keinen Fehler ausgab.

## Nested Virtualization

Nested Virtualization heißt: eine VM darf selbst wieder KVM nutzen und VMs starten. Du brauchst das nicht für Kali oder CachyOS als Desktop-Gäste, aber es ist nützlich, sobald du *im Gast* erneut mit QEMU/KVM oder mit Containern-in-VMs experimentierst — also genau die Lern-Übung, für die dieses Repo da ist.

```bash
# AMD-Host: "Y" oder "1" bedeutet aktiviert.
cat /sys/module/kvm_amd/parameters/nested
# (Auf Intel-Hosts hiesse die Datei .../kvm_intel/parameters/nested.)
```

Dieser AMD-Host kann nested virt. Steht hier `N`/`0`, schaltest du es modulweit ein — reversibel, über eine modprobe-Option:

```bash
echo 'options kvm_amd nested=1' | sudo tee /etc/modprobe.d/kvm-nested.conf
# Greift nach Neuladen des Moduls bzw. nach einem Reboot.
```

Damit der Gast die Erweiterung auch sieht, gibst du seiner virtuellen CPU das Host-Profil weiter (`-cpu host` roh bzw. `--cpu host-passthrough` in libvirt) — diese Flags lernst du in [Kapitel 02](02-erstes-iso-booten.md) und [Kapitel 07](07-libvirt-virt-install.md) ohnehin kennen, sie sind hier nur der Träger der Nesting-Fähigkeit.

## Host-Lage auf einen Blick

Auf diesem konkreten Host ist die Vorbereitung erledigt — die Prüfungen oben dienen dem Verständnis, nicht der Reparatur:

- Debian 13 „trixie", Kernel 6.12, AMD-CPU mit `svm`, 16 Kerne — KVM-fähig, nested virt möglich.
- `/dev/kvm` vorhanden, Nutzer in `kvm` und `libvirt` → kein `sudo` für den Alltag.
- QEMU 10.0.8, libvirt 11.3.0, OVMF 2025.02, swtpm 0.7.1, SPICE-Client installiert; nur `virtiofsd` fehlt bewusst.
- libvirtd aktiv, NAT-Netz `default` aktiv und auf Autostart.

Zwei Randbedingungen prägen alle folgenden Kapitel und sind hier schon zu nennen:

- **RAM ist knapp:** 15 GiB gesamt. 4 GiB pro VM (`VM_RAM_MB`) sind sicher, zwei große VMs gleichzeitig mit je 4–6 GiB werden eng, weil der Host selbst 3–4 GiB braucht. Plane Übungen nacheinander, nicht parallel.
- **Eine GPU:** Die einzelne NVIDIA RTX 2070 SUPER trägt den GNOME-Desktop unter Wayland. Echtes GPU-Passthrough (vfio) ist damit nicht praktikabel — es würde dem Host die Anzeige entziehen. Die Grafik in den Gästen läuft daher über virtio-gpu mit virgl (3D via OpenGL) über SPICE; Passthrough wäre erst mit einer zweiten GPU ein Thema. Mehr dazu in [Kapitel 05](05-grafik-und-desktop.md).

## Das Skript dazu

Du musst diese Prüfungen nicht einzeln von Hand abklappern. [`scripts/00-preflight.sh`](../scripts/00-preflight.sh) führt sie gebündelt aus — CPU-Virtualisierung, `/dev/kvm`, Gruppen, Pakete, libvirtd, das `default`-Netz, freier RAM und freier Platz in `VM_DIR` (`/storage/vms`) sowie nested virt. Das Skript ist **read-only**: es ändert nichts, es läuft bewusst ohne `set -e` durch alle Checks (nicht beim ersten Misserfolg abbrechen) und sammelt Warnungen in einer Zusammenfassung am Ende — dieselbe Logik wie das `inspect.sh` aus dem debian-admin-runbook.

```bash
./scripts/00-preflight.sh
```

Eine leere Warnungsliste am Ende heißt: der Host ist startklar. Steht dort etwas, ordnet jede Zeile sich genau einem der vier Pfeiler oben zu — und du behebst es hier, bevor du in [Kapitel 02](02-erstes-iso-booten.md) das erste ISO bootest.
