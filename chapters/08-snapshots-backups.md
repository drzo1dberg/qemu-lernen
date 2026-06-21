# Snapshots & Backups

## Warum es zählt

Snapshots sind die Sicherheitsleine beim Lernen. Du frierst den Zustand einer VM
ein, machst etwas Riskantes — ein Kernel-Update, einen Exploit in Kali, einen
verkorksten Treiber — und springst danach in einem Befehl zurück, als wäre nichts
gewesen. Das ist die VM-Variante von **„Reversible beats permanent"**: Solange ein
Schritt umkehrbar ist, darfst du ihn ausprobieren.

Aber genau hier liegt die Falle, vor der das Runbook warnt: **Ein Snapshot ist kein
Backup.** Ein Snapshot lebt in derselben qcow2-Datei (oder daneben, im selben
Verzeichnis, auf derselben Platte) wie die VM. Geht das Image kaputt, ist der
btrfs-Subvolume-Mount weg oder löschst du die VM versehentlich mit
`--remove-all-storage`, sind alle Snapshots mit weg. Ein Backup ist eine **zweite,
unabhängige Kopie an einem anderen Ort**. Beides hat seinen Platz, aber sie ersetzen
einander nicht. Dieses Kapitel trennt die beiden sauber und zeigt, wann welches
Werkzeug das richtige ist.

## Snapshot vs. Backup — der Unterschied in einem Satz

| | Snapshot | Backup |
|---|---|---|
| Was | Eingefrorener Zustand *innerhalb* der VM-Definition | Unabhängige Kopie der Disk (und ggf. XML) |
| Wo | Gleiche Datei/gleiches Verzeichnis, gleiche Platte | Anderer Ort, idealerweise andere Platte/Maschine |
| Zweck | Schnell vor/zurück beim Experimentieren | Überleben von Daten-/Hardware-/Bedienfehlern |
| Überlebt Image-Verlust | Nein | Ja |
| Kosten | Quasi sofort, wenig Platz | Voller Lese-/Schreibvorgang, voller Platz |

Merksatz, den du dir wie eine Runbook-Regel merkst: **Snapshot für „ich probiere
gleich etwas Riskantes". Backup für „ich will diesen Stand auch dann noch haben,
wenn die Platte stirbt".**

## libvirt-Snapshots mit virsh

Sobald eine VM unter libvirt definiert ist (siehe
[Kapitel 07](07-libvirt-virt-install.md)), verwaltest du Snapshots mit
`virsh snapshot-*`. Wie überall im Repo sprichst du dabei die **System-Instanz**
an (`qemu:///system`) — du bist in der Gruppe `libvirt`, also ohne `sudo`.

### Einen Snapshot anlegen

```bash
virsh -c qemu:///system snapshot-create-as kali \
  --name clean \
  --description "frische Installation, vor den Uebungen" \
  --atomic
```

- `snapshot-create-as` baut den Snapshot aus den Kommandozeilen-Argumenten (statt
  aus einer XML-Datei).
- `--name` ist der Bezeichner, über den du später zurückspringst.
- `--atomic` lässt den Vorgang entweder ganz oder gar nicht passieren — kein
  halbfertiger Snapshot, falls etwas schiefgeht.

Ist die VM **ausgeschaltet**, bekommst du einen reinen Disk-Snapshot. Läuft sie,
nimmt libvirt standardmäßig auch den **RAM-Zustand** mit auf (dazu unten mehr).

### Snapshots auflisten

```bash
virsh -c qemu:///system snapshot-list kali
```

Die Ausgabe zeigt Name, Erstellungszeitpunkt und Zustand (`shutoff` oder
`running`). Den aktuell aktiven Snapshot bekommst du mit
`virsh -c qemu:///system snapshot-current kali --name`.

### Zurückspringen (revert)

```bash
virsh -c qemu:///system snapshot-revert kali --snapshot clean
```

Das verwirft **alles**, was seit dem Snapshot passiert ist, und versetzt die VM
exakt in den Zustand zurück. Hat der Snapshot RAM-State, läuft die VM danach
weiter, als hättest du sie nie angehalten; ohne RAM-State landet sie im
ausgeschalteten Zustand und du startest sie neu.

`snapshot-revert` ist selbst destruktiv für den *aktuellen* Lauf — was du seit dem
Snapshot getan hast, ist weg. Das ist der Sinn der Sache, aber sei dir sicher, dass
du nichts behalten willst, bevor du revertierst.

### Einen Snapshot löschen

```bash
virsh -c qemu:///system snapshot-delete kali --snapshot clean
```

Löscht nur den Snapshot, nicht die VM. Bei externen Snapshots (siehe unten) führt
libvirt dabei je nach Lage ein Merge der Overlay-Datei in die Basis durch.

## Intern vs. extern

qcow2 kann Snapshots auf zwei Arten ablegen, und der Unterschied ist mehr als ein
Detail:

**Interne Snapshots** liegen *in derselben qcow2-Datei* wie die laufenden Daten.
Eine einzige Datei enthält Basiszustand und alle Snapshots. Das ist bequem (eine
Datei, leicht zu kopieren) und das Default-Verhalten von `snapshot-create-as` ohne
weitere Flags. Nachteil: Die Datei wächst und wird komplexer, und das Mitnehmen des
RAM-States in interne Snapshots ist der klassische, gut abgehangene Weg.

**Externe Snapshots** frieren die bisherige Datei *read-only* ein und schreiben ab
jetzt in eine neue Overlay-Datei, die auf die alte als Backing-File zeigt — genau
das CoW-Overlay-Prinzip aus [Kapitel 03](03-disk-images-qcow2.md). Das ist die
modernere, von libvirt bevorzugte Variante, sie skaliert besser und das Einfrieren
geht schneller. Preis: mehr Dateien, und das Wieder-Zusammenführen (Blockcommit)
ist ein eigener Schritt.

Externen Disk-Snapshot explizit anfordern:

```bash
virsh -c qemu:///system snapshot-create-as kali \
  --name vor-update \
  --disk-only \
  --atomic \
  --diskspec vda,snapshot=external
```

- `--disk-only` nimmt bewusst **keinen** RAM-State mit (nur die Disk).
- `--diskspec vda,snapshot=external` legt fest, dass für die Platte `vda` ein
  externes Overlay angelegt wird.

Für reines Lernen reichen interne Snapshots völlig; der `snapshot.sh`-Wrapper unten
nimmt dir die Entscheidung ohnehin ab. Wissen, dass es beide Sorten gibt, hilft
dir nur, wenn `snapshot-list` plötzlich Overlay-Dateien neben deinem Image zeigt.

## Mit oder ohne RAM-State

- **Mit RAM-State** (Default, wenn die VM beim Snapshot *läuft*): libvirt schreibt
  den kompletten Arbeitsspeicher mit weg. Revert bringt dich an genau den Punkt
  zurück, inklusive offener Programme — wie Standby. Kostet Platz in Höhe des
  zugewiesenen RAMs (bei 4 GiB also grob 4 GiB pro Snapshot) und dauert beim
  Anlegen entsprechend.
- **Ohne RAM-State** (`--disk-only`, oder VM war aus): nur der Plattenzustand wird
  festgehalten. Sparsam und schnell, aber der Revert landet in einem
  ausgeschalteten Gast — als hättest du ihm im laufenden Betrieb den Strom gezogen.
  Für „sauberer Ausgangspunkt vor einer Übung" ist das meist genau richtig: VM aus,
  Snapshot, fertig.

Faustregel: **Riskanter Schritt mitten im Betrieb → mit RAM-State. Definierter
Ausgangspunkt für wiederholbare Übungen → VM herunterfahren, dann Snapshot ohne
RAM-State.** Für Kali ist Letzteres der Normalfall (siehe
[Kapitel 09](09-kali-vm-sicher.md): Snapshot „clean" vor den Übungen).

## Backups: die unabhängige Kopie

Ein Snapshot bleibt im selben Boot. Für ein echtes Backup brauchst du eine Kopie,
die auch dann existiert, wenn das Original verschwindet — die zweite Hälfte von
**„Verify before trust"**: Vertraue erst, dass du wiederherstellen kannst, wenn du
eine separate Kopie hast.

### Saubere Disk-Kopie mit qemu-img convert

Die solideste Methode ist `qemu-img convert` bei **ausgeschalteter VM**. Das liest
das Image vollständig und schreibt eine konsolidierte, defragmentierte Kopie —
inklusive eventueller interner Snapshots in genau dem Format, das du wählst.

```bash
# VM zuerst sauber herunterfahren (Gast-Agent, siehe Kapitel 07/12).
virsh -c qemu:///system shutdown kali

# Konsolidierte Kopie auf eine andere Platte schreiben.
qemu-img convert -p -O qcow2 \
  /storage/vms/kali.qcow2 \
  /home/michael/backups/kali-$(date +%Y%m%d).qcow2
```

- `-p` zeigt eine Fortschrittsanzeige.
- `-O qcow2` setzt das Ziel-Format (auch `raw` möglich; siehe
  [Kapitel 03](03-disk-images-qcow2.md) zum raw-vs-qcow2-Abwägen).
- Das Ziel liegt bewusst **auf einer anderen Platte** als `VM_DIR`: Hier auf der
  NVMe `/home`, nicht auf der btrfs-Platte unter `/storage/vms`. Eine Kopie neben
  dem Original ist kein Backup.

**Warum aus ist Pflicht:** Eine laufende VM schreibt fortlaufend in ihr Image. Eine
Kopie davon im Flug wäre crash-konsistent bis inkonsistent — wie ein Stromausfall
mitten im Schreiben. Für ein verlässliches Backup gilt: erst `shutdown`, dann
`qemu-img convert`. (Online-Backups gehen mit externen Snapshots und
Blockcommit, das ist aber Betrieb für Fortgeschrittene und nichts fürs Lernrepo.)

### Die VM-Definition mitsichern

Das Disk-Image ist die eine Hälfte, die libvirt-XML die andere. Sichere sie mit:

```bash
virsh -c qemu:///system dumpxml kali > /home/michael/backups/kali-$(date +%Y%m%d).xml
```

Damit kannst du die VM später per `virsh define kali-….xml` plus zurückkopiertem
Image vollständig wiederherstellen. Bei UEFI-VMs (siehe
[Kapitel 06](06-uefi-secureboot-tpm.md)) gehört zur vollständigen Sicherung auch
die **pro-VM beschreibbare NVRAM-Datei** (`OVMF_VARS`-Kopie) im `VM_DIR` — sonst
verlierst du Boot-Einträge und Secure-Boot-Variablen.

## Das Btrfs-Detail

`VM_DIR` (`/storage/vms`) liegt auf btrfs. btrfs hat eigene Subvolume-Snapshots
(`btrfs subvolume snapshot`), die unabhängig von qcow2/libvirt arbeiten. Verlockend,
aber **vermisch die Ebenen nicht ohne Grund**: Für VM-Zustände sind libvirt-/qcow2-
Snapshots das passende, portable Werkzeug — sie wissen, was eine VM ist, und reisen
mit dem Image mit. btrfs-Snapshots sind dateisystem-weit und eher etwas für die
Host-Sicherung im Stil deines Runbook-snapper-Setups. Und denk an das
Doppel-CoW-Thema aus [Kapitel 03](03-disk-images-qcow2.md): `make-disk.sh` setzt
`chattr +C` auf das Image-Verzeichnis, damit qcow2-auf-btrfs nicht fragmentiert.

## Immer-zuerst-Regel

Bevor du etwas Riskantes tust — Distro-Upgrade, neuer Kernel, ein Exploit in Kali,
ein Treiber-Experiment, irgendetwas, das den Gast unbootbar machen könnte —:
**erst Snapshot, dann Risiko.** Das kostet Sekunden und spart dir die
Neuinstallation. In den VM-Kapiteln ist das fest verdrahtet: Kali bekommt einen
Snapshot „clean" nach der Installation
([Kapitel 09](09-kali-vm-sicher.md)), CachyOS nutzt Snapshots vor jedem größeren
`pacman -Syu` ([Kapitel 10](10-cachyos-vm.md)). Der laufende Betrieb und die
Aufräum-Disziplin stehen in [Kapitel 12](12-betrieb-und-wartung.md).

## Das Skript dazu

[`scripts/snapshot.sh`](../scripts/snapshot.sh) ist der virsh-Wrapper, der die
vier Operationen oben bündelt und die immer gleichen `-c "$LIBVIRT_URI"`-Flags
sowie die `confirm`-Abfrage vor dem Löschen für dich erledigt.

```bash
# Vor den Uebungen einen sauberen Ausgangspunkt festhalten:
./scripts/snapshot.sh create kali clean

# Was habe ich angelegt?
./scripts/snapshot.sh list kali

# Nach dem Experimentieren zurueck auf den sauberen Stand:
./scripts/snapshot.sh revert kali clean

# Einen nicht mehr gebrauchten Snapshot wegraeumen (fragt vorher nach):
./scripts/snapshot.sh delete kali clean
```

Für das eigentliche Backup einer VM gibt es bewusst kein Skript: `shutdown`,
`qemu-img convert` auf eine andere Platte und `dumpxml` sind so wenige, so
bewusste Schritte, dass du sie von Hand und mit Verstand machen sollst — ein
Backup, das man automatisch wegklickt, prüft man auch nie. **„No test, no
claim":** Ein Backup zählt erst, wenn du einmal eine Wiederherstellung daraus
ausprobiert hast.
