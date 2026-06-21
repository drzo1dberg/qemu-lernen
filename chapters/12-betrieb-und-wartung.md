# Betrieb & Wartung

## Warum es zählt

Eine VM aufzusetzen ist ein einmaliger Akt; sie über Wochen sauber zu betreiben
ist der eigentliche Job. Die Fehler, die hier wehtun, sind leise: ein vergessener
Autostart, der beim nächsten Reboot 8 GiB RAM vom Host abzieht und den Desktop ins
Swappen treibt; eine VM, die per `destroy` hart abgewürgt statt sauber
heruntergefahren wurde und beim nächsten Boot ein fsck fährt; ein gelöschtes Gast,
dessen 60-GiB-qcow2 und NVRAM-Datei aber liegenbleiben und die btrfs-Platte
zumüllen. Dieses Kapitel bündelt die Dauerbetriebs-Disziplin: was beim Reboot
hochfährt, wie viel ein Gast bekommt, wie man ihn richtig stoppt und wie man Reste
vollständig wegräumt. Das Endziel — eine Kali- und eine CachyOS-VM ruhig
nebeneinander auf 15 GiB Host-RAM — steht und fällt mit diesen Routinen.

## Autostart: selektiv, nie pauschal

`virsh` definiert pro Domain, ob sie beim Hochfahren des libvirt-Daemons
automatisch startet. Default ist *aus*, und das soll meistens so bleiben. Bei nur
15 GiB Host-RAM ist Autostart eine bewusste Entscheidung, kein Default.

```bash
# Status aller Domains samt Autostart-Spalte
virsh -c qemu:///system list --all --autostart

# Autostart fuer eine VM einschalten / wieder ausschalten
virsh -c qemu:///system autostart cachyos
virsh -c qemu:///system autostart --disable cachyos
```

Faustregel: **Kali bekommt nie Autostart.** Eine offensive Distro, die ungefragt
beim Login hochkommt — womöglich noch am isolierten Netz, das du gerade fürs Update
auf NAT umgestellt hattest — ist genau die Art stiller Zustand, die du nicht
willst. Kali startest du von Hand, wenn du sie brauchst (siehe
[Kapitel 09](09-kali-vm-sicher.md)). CachyOS als möglicher Daily-Driver darf
Autostart bekommen, aber auch dort gilt: nur eine VM gleichzeitig im Autostart, und
nur, wenn ihr RAM-Budget den Host nicht erstickt.

Autostart heißt „startet mit dem Daemon", nicht „startet mit dem Desktop". Auf
`qemu:///system` startet die VM also beim Boot des Hosts, lange bevor du dich in
GNOME einloggst — sie läuft dann headless im Hintergrund, bis du dich mit
`virt-viewer` oder `virt-manager` verbindest. Das ist gewollt für Server-artige
Gäste, aber überraschend, wenn man eine Desktop-VM erwartet.

## Ressourcen-Limits: das RAM-Budget des Hosts ernst nehmen

Der Host hat **15 GiB RAM gesamt** und braucht selbst ~3–4 GiB für GNOME/Wayland,
Browser und den Rest. Das ist die harte Grenze, an der sich der ganze Betrieb
orientiert.

| Szenario | RAM-Verteilung | Urteil |
|---|---|---|
| Eine VM mit 4 GiB | 4 GiB Gast + ~4 GiB Host + Reserve | sicher, der Normalfall |
| Eine VM mit 6 GiB | 6 GiB Gast + ~4 GiB Host | geht, wenig Luft |
| Zwei VMs mit je 4 GiB | 8 GiB Gäste + ~4 GiB Host | eng, Host swappt unter Last |
| Zwei große VMs mit je 6 GiB | 12 GiB Gäste | nicht machbar, Host erstickt |

Der Default `VM_RAM_MB=4096` aus `config.env` ist genau auf diese Lage geeicht. Die
ehrliche Regel: **nicht beide großen VMs gleichzeitig.** Wenn du Kali-Übungen
machst, lass CachyOS aus, und umgekehrt.

VMs verteilen nicht automatisch RAM zwischen sich zurück. Zwei Hebel mildern das:

```bash
# Aktuellen RAM-Verbrauch einer laufenden VM ansehen
virsh -c qemu:///system dominfo cachyos
virsh -c qemu:///system dommemstat cachyos

# Live-RAM einer Domain absenken (nur bis zum konfigurierten Maximum,
# und nur, wenn ein virtio-balloon-Geraet vorhanden ist -- unsere
# Installer-Rezepte richten es ein)
virsh -c qemu:///system setmem cachyos 3072M --live
```

`virtio-balloon` (von den rohen Runnern in [Kapitel 02](02-erstes-iso-booten.md) und
den libvirt-Rezepten in [Kapitel 07](07-libvirt-virt-install.md) gesetzt) erlaubt
dem Host, ungenutzten Gast-RAM zurückzuholen. Verlass dich nicht blind darauf — es
ist eine Reserve, kein Freibrief für Überbuchung. Die vCPU-Seite ist unkritischer:
16 Kerne, `VM_VCPUS=4` pro Gast überbucht die CPU nicht spürbar, weil VMs selten
alle vCPUs gleichzeitig auslasten.

## VMs sauber herunterfahren

Es gibt zwei Wege, eine VM zu stoppen, und sie sind nicht austauschbar — das ist
die VM-Variante von „Reversible beats permanent":

```bash
# Sauber: schickt ACPI-/Guest-Agent-Signal, der Gast faehrt sein OS herunter.
# Das Richtige fuer den Normalfall.
virsh -c qemu:///system shutdown cachyos

# Hart: zieht der VM den Stecker. Wie Netzstecker raus -- Datenverlust,
# evtl. fsck/Reparatur beim naechsten Boot. Nur bei haengendem Gast.
virsh -c qemu:///system destroy cachyos
```

`shutdown` braucht einen Gast, der das Signal hört. Dafür sorgt der
**qemu-guest-agent** im Gast, den `provision-guest.sh` (siehe
[Kapitel 11](11-wie-zuhause-provisioning.md)) installiert und aktiviert. Ohne ihn
bzw. ohne sauber konfiguriertes ACPI ignoriert mancher Gast das `shutdown` und du
landest doch beim `destroy`. Prüfe vor dem ersten Reboot-Test, ob der Agent läuft:

```bash
# Verbindung zum Gast-Agenten testen (gibt {"return":{}} bei Erfolg)
virsh -c qemu:///system qemu-agent-command cachyos '{"execute":"guest-ping"}'
```

Für den geordneten Host-Reboot fährt libvirt definierte Gäste über
`libvirt-guests` selbst herunter, falls aktiviert. Verlass dich nicht darauf, ohne
es geprüft zu haben (**Verify before trust**): mach im Zweifel vorher manuell
`virsh shutdown` und warte, bis `virsh list` die VM nicht mehr zeigt. Wer eine VM
nur kurz parken will, statt sie herunterzufahren, nimmt `virsh managedsave cachyos`
— das friert den RAM-Zustand auf Platte ein und gibt den RAM frei; der nächste
`start` taut ihn wieder auf.

## Gäste vollständig wegräumen

Ein Gast besteht aus mehr als seiner XML-Definition: Disk-Image in `VM_DIR`
(`/storage/vms`), die pro-VM beschreibbare NVRAM-Datei (die UEFI-VARS-Kopie aus
[Kapitel 06](06-uefi-secureboot-tpm.md)), evtl. Snapshots. Wer nur
`virsh undefine` macht, löscht die Definition und lässt den Rest als Datenmüll
liegen.

```bash
# Erst stoppen, falls noch laufend
virsh -c qemu:///system destroy altevm 2>/dev/null || true

# Dann vollstaendig entfernen: Definition + NVRAM + ALLE zugehoerigen
# Storage-Volumes. --nvram raeumt die UEFI-VARS-Kopie mit weg.
virsh -c qemu:///system undefine altevm --nvram --remove-all-storage
```

`--remove-all-storage` ist destruktiv und löscht die qcow2-Images mitsamt Inhalt.
Behandle es wie `rm -rf`: erst sicher sein, dass du den Gast wirklich nicht mehr
brauchst, idealerweise vorher ein Backup oder ein letzter Snapshot (siehe
[Kapitel 08](08-snapshots-backups.md)). Wenn du die Disk behalten, aber die
Definition loswerden willst, lass die Storage-Flags weg und räum das Image später
bewusst von Hand auf.

Was nach einem unvollständigen Aufräumen oft übrigbleibt, findest du so:

```bash
# Verwaiste Images im VM-Verzeichnis auflisten
ls -lh /storage/vms

# Verwaiste NVRAM-Dateien (libvirt legt sie hier ab)
ls -lh /var/lib/libvirt/qemu/nvram

# Was libvirt noch als Volume kennt
virsh -c qemu:///system vol-list default --details
```

## Disk-Hygiene auf btrfs

`VM_DIR` liegt auf btrfs, und das hat zwei Konsequenzen für den Dauerbetrieb (die
Grundlage steht in [Kapitel 03](03-disk-images-qcow2.md)).

Erstens das **doppelte Copy-on-Write**: btrfs ist selbst CoW, qcow2 auch. Übereinander
fragmentiert das die Image-Datei stark, je länger und intensiver die VM läuft.
`make-disk.sh` setzt deshalb beim Anlegen automatisch `chattr +C` auf das
Verzeichnis — wirksam nur für *danach* neu erstellte Dateien. Prüfen lässt sich der
Status jederzeit:

```bash
# 'C' im Attribut-Feld = CoW ist fuer diese Datei aus (gewollt)
lsattr /storage/vms/cachyos.qcow2
```

Wenn ein Image entgegen der Erwartung *ohne* `C` angelegt wurde, lässt sich das
nicht nachträglich umflaggen, ohne die Datei neu zu schreiben — am saubersten per
`cp --reflink=never` in ein bereits `chattr +C`-markiertes Verzeichnis. Im Zweifel
neu anlegen mit `make-disk.sh`.

Zweitens **Speicher zurückgeben**: ein dünn provisioniertes qcow2 wächst mit der
Nutzung und schrumpft nicht von allein, wenn der Gast Dateien löscht. Aufräumen
geht bei *ausgeschalteter* VM:

```bash
# Im Gast vorher die freien Bloecke nullen (Linux), dann im Host:
# VM stoppen, danach das Image kompaktieren.
virsh -c qemu:///system shutdown cachyos   # warten bis aus
qemu-img check /storage/vms/cachyos.qcow2
qemu-img convert -O qcow2 /storage/vms/cachyos.qcow2 /storage/vms/cachyos-neu.qcow2
```

`qemu-img convert` schreibt ein frisches, kompaktes Image; danach prüfen, das alte
ersetzen, NVRAM-Datei behalten. Behalte den freien Platz im Blick — `00-preflight.sh`
meldet ihn, aber im laufenden Betrieb reicht ein schneller Griff:

```bash
df -h /storage/vms
```

## Update-Kadenz: Kali und CachyOS sind nicht gleich

Die beiden Gäste leben in unterschiedlichen Rhythmen, und das beeinflusst, wann und
wie du sie wartest.

**CachyOS** ist Arch-basiert und *rolling*. Updates kommen laufend, also regelmäßig
einspielen, aber mit pacman-Disziplin (wie in seinem Runbook-Kapitel 09): **nie ein
Partial-Upgrade** (`pacman -Sy paket` ohne volles `-Syu` ist die häufigste Bruchstelle),
immer `pacman -Syu` als Ganzes, `linux-lts` als Fallback-Kernel installiert lassen,
snapper/Snapshots vor größeren Sprüngen. Vor jedem nennenswerten Update ein
libvirt-Snapshot (siehe unten) — das ist die Wegwerf-Rückfahrkarte, wenn ein Rolling-Update
quer schießt.

**Kali** läuft am isolierten Netz und sieht das Internet nur in einem *kurzen,
bewussten NAT-Fenster*. Die Kadenz ist daher gerafft: Snapshot „clean" machen, Netz
kurz auf NAT umhängen (VM herunterfahren, die Interface-Quelle per `virsh edit` auf
das `default`-Netz stellen, starten — der genaue Ablauf steht in
[Kapitel 09](09-kali-vm-sicher.md); alternativ Kali einmal mit `--net default`
aufsetzen), `apt update && apt full-upgrade`, danach
**sofort zurück ins isolierte Netz**. Updates sind kein Grund, Kali dauerhaft ans
Internet zu lassen.

Gemeinsam für beide: Update nur bei VM, die du gerade aktiv betreust, nie „nebenbei"
während die andere große VM auch läuft (RAM-Budget). Und immer der Reihenfolge
Snapshot → Update → testen → ggf. revert folgen.

## Betriebs-Checkliste

Diese Liste ist der wiederkehrende Wartungs-Durchgang, etwa monatlich oder vor/nach
intensiver Nutzung:

- [ ] `virsh -c qemu:///system list --all --autostart` — läuft nur, was laufen soll?
      Hat Kali wirklich *keinen* Autostart?
- [ ] `free -h` und `df -h /storage/vms` — RAM-Reserve da, Platte nicht vollgelaufen?
- [ ] Snapshots aufräumen: alte „clean"-Stände, die du nicht mehr brauchst, kosten
      Platz — `./scripts/snapshot.sh list <vm>`, ungenutzte mit `delete` weg.
- [ ] Verwaiste Images/NVRAM in `/storage/vms` und `/var/lib/libvirt/qemu/nvram`
      nach gelöschten VMs aufgespürt und entfernt?
- [ ] Gewachsene qcow2-Images bei ausgeschalteter VM kompaktiert
      (`qemu-img convert`)?
- [ ] Beide Gäste auf aktuellem Update-Stand — CachyOS voll `-Syu`, Kali im
      NAT-Fenster `full-upgrade` und zurück ins isolierte Netz?
- [ ] Guest-Agent in jedem Gast erreichbar (`qemu-agent-command ... guest-ping`),
      damit `shutdown` sauber greift?
- [ ] Sicheres Backup der wichtigen Disk außerhalb von btrfs (ein Snapshot ist kein
      Backup, siehe [Kapitel 08](08-snapshots-backups.md))?

## Faustregeln

1. **Autostart ist eine Entscheidung, kein Default.** Höchstens eine VM im
   Autostart, niemals Kali. Was beim Reboot hochfährt, frisst RAM, bevor du
   eingeloggt bist.
2. **Nicht beide großen VMs gleichzeitig.** 4 GiB pro Gast sind sicher, 8 GiB an
   Gästen lassen dem Host kaum Luft. Eine zur Zeit.
3. **`shutdown`, nicht `destroy`.** Der Stecker kommt nur raus, wenn der Gast hängt
   — und das ist die Ausnahme, nicht die Routine.
4. **Löschen heißt vollständig löschen.** `undefine --nvram --remove-all-storage`,
   sonst bleiben qcow2- und NVRAM-Reste als Datenmüll liegen. Behandle die
   Storage-Flags wie `rm -rf`.
5. **Snapshot vor jedem Risiko.** Vor Update, vor Experiment, vor riskanter
   Konfiguration. Reversible beats permanent — aber ein Snapshot ist kein Backup.
6. **btrfs + qcow2 brauchen `chattr +C` und gelegentliches Kompaktieren.** Sonst
   fragmentiert und wächst es still vor sich hin.
7. **Update-Rhythmus pro Distro:** CachyOS rolling, immer voll `-Syu`, nie partial;
   Kali nur im kurzen NAT-Fenster, dann sofort wieder isoliert.

## Das Skript dazu

Die meisten Wartungsbefehle hier sind reine `virsh`- und `qemu-img`-Einzeiler, die
du direkt absetzt. Den einen Schritt, den du am häufigsten brauchst — Snapshots als
Rückfahrkarte vor jedem Update und jedem Risiko — kapselt `snapshot.sh`:

```bash
# Vor einem CachyOS-Update einen Wiederherstellungspunkt anlegen
./scripts/snapshot.sh create cachyos vor-update

# Vorhandene Snapshots ansehen und alte aufraeumen
./scripts/snapshot.sh list cachyos
./scripts/snapshot.sh delete cachyos vor-update

# Wenn ein Update quer schiesst: zurueck auf den Punkt davor
./scripts/snapshot.sh revert cachyos vor-update
```

Den Host-Zustand (freier RAM, freier Platz in `VM_DIR`, aktive Netze) prüfst du
jederzeit read-only mit dem Preflight-Check aus [Kapitel 01](01-host-voraussetzungen.md):

```bash
./scripts/00-preflight.sh
```
