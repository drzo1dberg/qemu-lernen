# Erstes Lebenszeichen: ein ISO mit roher QEMU-CLI booten

## Warum es zählt

Bevor libvirt die ganze Arbeit übernimmt, lohnt es sich, einmal die nackte
`qemu-system-x86_64`-Kommandozeile zu sehen. Jede Option, die `virt-install`
später aus einem XML zusammensetzt, hat hier eine direkte Entsprechung — und wenn
eine VM später nicht startet, langsam ist oder kein Bild zeigt, suchst du den
Fehler auf genau dieser Ebene. Das ist der „Understand before you disable"-Teil:
Du sollst die Bausteine kennen, nicht nur den Knopf drücken. Wir booten dafür ein
**Live-ISO ohne Installation** — keine Festplatte wird beschrieben, nichts am Host
verändert, der Lauf ist vollständig wegwerfbar. Ein risikofreies erstes
Lebenszeichen.

Das mentale Modell der Schichten (QEMU, KVM, libvirt) steht in
[Kapitel 00](00-mentales-modell.md); dass dein Host alles mitbringt, prüfst du in
[Kapitel 01](01-host-voraussetzungen.md). Dieses Kapitel setzt beides voraus.

## Das Grundgerüst

Ein minimaler, aber sinnvoller Aufruf, der ein ISO live bootet, sieht so aus:

```bash
qemu-system-x86_64 \
  -enable-kvm \
  -machine q35 \
  -cpu host \
  -smp 4 \
  -m 4096 \
  -cdrom /storage/vms/iso/kali-live.iso \
  -boot d \
  -display gtk,gl=on \
  -device virtio-vga-gl
```

Das genügt, um ein Live-System hochzufahren. Wir gehen jede Flag einzeln durch —
das ist der eigentliche Lerninhalt.

## Die Flags Stück für Stück

### `-enable-kvm` — der Unterschied zwischen Emulation und Virtualisierung

Ohne diese Flag emuliert QEMU jede CPU-Instruktion in Software. Das funktioniert,
ist aber zehn- bis hundertfach langsamer. `-enable-kvm` reicht die Gast-CPU über
das Kernel-Modul KVM direkt an deine echte AMD-CPU durch (AMD-V / `svm`). Erst
damit wird aus „Emulator" ein „Virtualisierer". Dass `/dev/kvm` existiert und du
in der Gruppe `kvm` bist, hat [Kapitel 01](01-host-voraussetzungen.md) geprüft;
fehlt KVM, bricht QEMU hier mit einer klaren Fehlermeldung ab. `run-iso.sh` weist
beim Start ausdrücklich darauf hin, dass die Beschleunigung von KVM kommt.

### `-machine q35` — das virtuelle Mainboard

`-machine` wählt den emulierten Chipsatz. Der alte Default `pc` (i440FX) stammt
aus den 90ern; **`q35`** ist das moderne Pendant mit PCI-Express, das du für UEFI,
virtio und alles Aktuelle willst. Faustregel: immer `q35`, außer du hast einen
konkreten Grund dagegen.

### `-cpu host` — zeig dem Gast die echte CPU

`-cpu host` legt dem Gast deine tatsächlichen CPU-Eigenschaften offen, statt eines
generischen Modells. Das ist die schnellste Variante und das, was du auf einem
Rechner willst, auf dem Host und Gast dieselbe Hardware teilen. Der Preis: ein so
konfigurierter Gast lässt sich nicht problemlos auf eine andere CPU live-migrieren
— für eine Lern- und Daily-Driver-VM auf genau diesem Host irrelevant. In libvirt
heißt dasselbe später `--cpu host-passthrough` (siehe
[Kapitel 07](07-libvirt-virt-install.md)).

### `-smp 4` — wie viele virtuelle Kerne

`-smp` setzt die Anzahl der vCPUs. Der Host hat 16 Kerne; 4 sind ein vernünftiger
Default für eine Lern-VM und entsprechen `VM_VCPUS` aus der `config.env`. Mehr ist
selten nötig und nimmt dem Host nur Luft.

### `-m 4096` — Arbeitsspeicher in MiB

`-m` gibt dem Gast hier 4096 MiB (4 GiB) — der sichere Default `VM_RAM_MB`. **Wichtig
für genau diesen Host:** Es sind nur **15 GiB RAM insgesamt** verbaut, und der Host
(GNOME auf Wayland) braucht selbst rund 3–4 GiB. 4 GiB pro VM sind sicher; **zwei
große VMs gleichzeitig auf je 4–6 GiB wird eng.** Ehrlich gesagt: plane VMs nicht
gleichzeitig ein, wenn beide Speicher brauchen.

### `-cdrom ISO` + `-boot d` — das Installationsmedium

`-cdrom` hängt das ISO als virtuelles CD/DVD-Laufwerk ein. `-boot d` sagt der
Firmware, von der CD zu booten („d" = das CD-ROM, historisch nach DOS-Laufwerks­buchstaben).
Zusammen ergibt das einen Live-Boot vom ISO. Verifizierte ISOs liegen per Konvention
in `ISO_DIR` (Default `/storage/vms/iso`) — wie du sie sicher herunterlädst und die
Prüfsumme verifizierst, steht beim ISO-Download (`Verify before trust`).

### `-drive file=...,if=virtio` — die Festplatte (paravirtualisiert)

Für einen reinen Live-Boot brauchst du keine Disk. Sobald du installieren willst,
hängst du eine an:

```bash
  -drive file=/storage/vms/test.qcow2,if=virtio,format=qcow2
```

`if=virtio` ist der Kern: **virtio** ist ein *paravirtualisierter* Bus. Statt echte
Hardware (etwa eine SATA-Platte) bitweise nachzubauen, vereinbaren Gast und Host
ein schlankes, für Virtualisierung gemachtes Protokoll — deutlich schneller und
sparsamer. Dasselbe Prinzip nutzt `virtio-net` fürs Netz und `virtio-vga` für die
Grafik. Der Gast braucht dafür virtio-Treiber; aktuelle Linux-Kernel (Kali,
CachyOS) bringen sie mit. `format=qcow2` muss explizit dabeistehen, damit QEMU das
Image-Format nicht raten muss. Wie qcow2 funktioniert (Thin Provisioning,
Backing-Files, Snapshots) und warum auf btrfs `chattr +C` nötig ist, behandelt
[Kapitel 03](03-disk-images-qcow2.md).

### Display: `-display gtk,gl=on -device virtio-vga-gl`

Ohne Display-Flag öffnet QEMU ein einfaches Fenster. Für eine brauchbare grafische
Oberfläche koppelst du zwei Dinge:

- `-device virtio-vga-gl` — eine paravirtualisierte Grafikkarte mit OpenGL-Pfad
  (virgl), die 3D-Befehle des Gasts auf die echte GPU des Hosts weiterreicht.
- `-display gtk,gl=on` — ein lokales GTK-Fenster mit aktiviertem OpenGL.

Auf diesem Host (eine einzige NVIDIA RTX 2070 SUPER) ist das der richtige Weg:
**virtio-gpu + virgl** liefert beschleunigte Grafik, ohne die GPU dem Host
wegzunehmen. Echtes GPU-Passthrough scheidet hier aus — es würde den Desktop
abklemmen und braucht eine zweite GPU. Die Alternative `-display spice-app,gl=on`
startet lokal einen `remote-viewer` und bringt Clipboard- und USB-Komfort mit;
SPICE, virtio-gpu und der vdagent sind das Thema von
[Kapitel 05](05-grafik-und-desktop.md).

### Netz: standardmäßig user-mode

Gibst du keine Netz-Flag an, hängt QEMU den Gast über user-mode-Netzwerk (slirp)
ans Internet — bequem für einen Live-Test, ohne Host-Konfiguration. Explizit:

```bash
  -nic user,model=virtio-net-pci
```

Für ein Live-ISO reicht das. Welche Netzmodelle es gibt, was der Gast jeweils
erreichen kann und warum **Kali in ein isoliertes Netz gehört**, ist Stoff von
[Kapitel 04](04-netzwerk.md).

### Optional `--uefi` statt BIOS

Per Default bootet QEMU mit dem alten SeaBIOS. Modernes UEFI lädst du über ein
Paar OVMF-Firmware-Dateien (read-only Code plus eine pro-VM beschreibbare
Variablen-Kopie). Die rohen `-drive if=pflash`-Flags und warum die Trennung wichtig
ist, erklärt [Kapitel 06](06-uefi-secureboot-tpm.md) — `run-iso.sh` nimmt dir das
mit der Option `--uefi` ab und legt die Variablen-Kopie selbst in `VM_DIR` an.

## Das Fenster bedienen: Maus-Grab und Monitor

Sobald das Gast-Fenster Fokus hat, „fängt" QEMU Maus und Tastatur ein, damit der
Gast sie bekommt.

- **Strg+Alt+G** gibt Maus und Tastatur wieder an den Host frei (Grab lösen). Merk
  dir diese Tastenkombination zuerst — sonst sitzt du im Gast fest.
- **Strg+Alt+2** schaltet in den **QEMU-Monitor**, eine textuelle Steuerkonsole für
  die laufende Maschine. Dort kannst du z.B. mit `info status` den Zustand abfragen,
  mit `system_powerdown` ein sauberes ACPI-Shutdown auslösen oder mit `quit` die VM
  hart beenden. **Strg+Alt+1** holt dich zurück zur Gast-Anzeige.

Das Nummernschema (`Strg+Alt+<Zahl>`) wechselt zwischen den Konsolen, die QEMU
bereitstellt: 1 ist der Gast-Bildschirm, 2 der Monitor. Ein hartes Beenden der VM
ist außerdem jederzeit per Schließen des Fensters möglich — bei einem Live-ISO ohne
Risiko, bei einer installierten VM nimmst du lieber `system_powerdown` oder den
Gast-Agenten.

## Das Skript dazu

Den ganzen oben erklärten Aufruf — KVM, q35, virtio-Disk, virtio-gpu+virgl, optional
UEFI, GTK oder SPICE — bündelt [`run-iso.sh`](../scripts/run-iso.sh) mit guten
Defaults. Es ist als Lern-Runner gedacht: es zeigt dir per `info`, welche Flags es
setzt und warum.

Ein Live-ISO mit GTK-Fenster booten:

```bash
./scripts/run-iso.sh /storage/vms/iso/kali-live.iso
```

Mit UEFI, mehr Kernen und SPICE-Anzeige:

```bash
./scripts/run-iso.sh /storage/vms/iso/cachyos.iso --uefi --cpus 6 --display spice
```

Wenn du gleich vom ISO aus auf eine vorbereitete Festplatte installieren willst,
hängst du sie mit `--disk` an:

```bash
./scripts/run-iso.sh /storage/vms/iso/cachyos.iso --disk /storage/vms/cachyos.qcow2 --uefi
```

Die vollständige Synopsis:

```bash
./scripts/run-iso.sh ISO [--disk DISK] [--ram MB] [--cpus N] [--uefi] [--display gtk|spice]
```

Wie du die passende qcow2-Disk erzeugst, steht in
[Kapitel 03](03-disk-images-qcow2.md); für den dauerhaften, definierten Betrieb über
libvirt geht es in [Kapitel 07](07-libvirt-virt-install.md) weiter.
