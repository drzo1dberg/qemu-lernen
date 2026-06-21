# Disk-Images verstehen: qcow2, Backing-Files, Snapshots

## Warum es zählt

Eine VM ist im Kern eine Datei: das Disk-Image. Wer dieses Format versteht, hat
zwei Dinge gewonnen, auf denen das ganze restliche Lernen aufbaut. Erstens
**wegwerfbares Experimentieren**: ein Backing-File (CoW-Overlay) gibt dir eine
unberührbare Basis und einen Schmierzettel obendrauf — kaputt experimentiert,
Overlay löschen, neu anfangen, die Basis bleibt sauber. Das ist „Reversible beats
permanent" in Reinform und der sicherste Weg, eine offensive Distro wie Kali zu
üben. Zweitens **knappe Ressourcen ehrlich nutzen**: thin provisioning belegt nur,
was der Gast wirklich schreibt — wichtig, wenn dein Image-Verzeichnis sich Platz
mit allem anderen teilt.

Der Haken auf diesem Host: `VM_DIR` (`/storage/vms`) liegt auf einer
**btrfs**-Platte. btrfs ist selbst Copy-on-Write, qcow2 ebenfalls. Beide
übereinander bedeuten doppeltes CoW und damit massive Fragmentierung. Das ist kein
theoretisches Detail, sondern der Grund, warum du *vor* dem ersten Image
`chattr +C` setzen musst. Dieses Kapitel erklärt, was qcow2 leistet, wann raw
besser ist, und wie du dem btrfs-Problem zuvorkommst, bevor es dich einholt.

## Das Format wählen: qcow2 vs. raw

Es gibt zwei Formate, die zählen.

- **raw** ist eine simple Eins-zu-eins-Datei: ein 40-GiB-Image belegt sofort 40 GiB
  (sofern nicht „sparse"). Keine Features, dafür maximale Performance und triviale
  Werkzeuge — `dd`, `losetup`, Mounten als Loop-Device, alles geht. raw ist die
  richtige Wahl, wenn du Snapshots und Overlays nicht im Image-Format brauchst
  (etwa weil btrfs sie auf Dateisystem-Ebene liefert) und Tempo zählt.

- **qcow2** (QEMU Copy-On-Write v2) ist das Arbeitsformat dieses Tutorials. Es kann:
  - **thin provisioning** — du legst nominell 40G an, die Datei wächst aber nur mit
    den tatsächlich geschriebenen Daten;
  - **Backing-Files** — ein Overlay, das nur Änderungen gegenüber einer Basis
    speichert (siehe unten);
  - **interne Snapshots** — mehrere Zustände in einer einzigen Datei;
  - optional Kompression und Verschlüsselung.

Faustregel: **qcow2 als Default**, weil Overlays und Snapshots beim Lernen mehr
wert sind als die letzten Prozent Durchsatz. raw nur bewusst, wenn du genau weißt,
warum.

Ein wichtiges Performance-Detail bleibt: das doppelte CoW auf btrfs trifft qcow2
besonders, weil qcow2 selbst Blöcke verschiebt. Deshalb gilt der `chattr +C`-Schritt
weiter unten als Pflicht, nicht als Kür.

## Ein Image anlegen

Das nackte Werkzeug ist `qemu-img`. Es gehört zum Paket `qemu-utils` (auf dem Host
vorhanden). Ein neues, leeres qcow2 mit nominell 40 GiB:

```bash
qemu-img create -f qcow2 /storage/vms/kali.qcow2 40G
```

`-f qcow2` setzt das Format, dann Pfad und Größe. Die Größe ist eine
**Obergrenze**, kein Vorab-Verbrauch: frisch angelegt ist die Datei nur wenige
hundert KiB groß und wächst mit dem, was der Gast schreibt (thin provisioning).
Größeneinheiten: `K`, `M`, `G`, `T`. `40G` heißt 40 GiB.

Das Format inspizieren:

```bash
qemu-img info /storage/vms/kali.qcow2
```

Die Ausgabe zeigt unter anderem `virtual size` (die nominelle Obergrenze, hier
40 GiB) und `disk size` (was die Datei real belegt). Genau die Lücke zwischen
beiden ist das thin provisioning. Steht ein `backing file`-Eintrag drin, ist das
Image ein Overlay (nächster Abschnitt).

Konsistenz prüfen, etwa nach einem unsauberen Abbruch:

```bash
qemu-img check /storage/vms/kali.qcow2
```

Findet `check` Lecks oder beschädigte Cluster, kann `qemu-img check -r leaks`
(bzw. `-r all`) reparieren. Mach das nur bei **heruntergefahrener** VM — ein Image
zu reparieren, das gerade beschrieben wird, zerstört es zuverlässig.

## Das btrfs-Doppel-CoW-Problem: `chattr +C` zuerst

`VM_DIR` ist `/storage/vms` auf der 3,6-TB-btrfs-Platte. btrfs macht Copy-on-Write,
qcow2 macht Copy-on-Write — übereinander gestapelt fragmentiert das Image stark,
und die VM wird mit der Zeit spürbar langsamer.

Das Gegenmittel ist, btrfs für diese Dateien das CoW abzuschalten:

```bash
chattr +C /storage/vms
```

Zwei Dinge, die hier oft schiefgehen und die du verstehen musst, bevor du es
benutzt („Understand before you disable"):

1. **`+C` wirkt nur für neu erstellte Dateien** im Verzeichnis. Auf eine Datei, die
   schon existiert und Daten enthält, hat das Setzen praktisch keinen Effekt mehr.
   Deshalb das Attribut **vor** dem ersten `qemu-img create` setzen — auf das
   *Verzeichnis*, damit neue Images es erben. Prüfen mit `lsattr`:

   ```bash
   lsattr /storage/vms/kali.qcow2   # zeigt das C in den Flags
   ```

2. `+C` deaktiviert für diese Dateien auch btrfs-Prüfsummen und teils die
   Komprimierung. Das ist der bewusste Preis für eine nicht-fragmentierende
   VM-Disk. Alternativen, falls du das nicht willst: die Platte/den Subvolume mit
   `nodatacow` mounten, oder schlicht **raw** statt qcow2 nehmen (raw verschiebt
   keine Blöcke und leidet weniger unter dem Doppel-CoW).

Wer das Lernen vereinfachen will, kann das Image stattdessen auf die NVMe legen
(`/home/michael/vms`, in `config.env` als `VM_DIR` eintragen): schneller und ohne
btrfs-CoW-Eigenheit, aber nur ~290 GB frei. Für eine Lern-VM völlig ausreichend.

Das mitgelieferte Skript `make-disk.sh` nimmt dir diesen Schritt ab: liegt `VM_DIR`
auf btrfs, setzt es `chattr +C` automatisch, bevor es das Image anlegt — du musst
nicht daran denken.

## Backing-Files: das CoW-Overlay als Sicherheitsnetz

Das hier ist die wichtigste Technik des Kapitels und der Kern von „wegwerfbar
experimentieren". Ein **Backing-File** ist ein qcow2-Image, das nur die
*Unterschiede* zu einer Basis speichert. Alles, was unverändert ist, liest es aus
der Basis; was der Gast neu schreibt, landet im Overlay. Die Basis selbst wird nie
verändert.

Erst eine Basis (oder du nimmst ein bereits installiertes Image als Basis):

```bash
qemu-img create -f qcow2 /storage/vms/kali-base.qcow2 40G
```

Dann ein Overlay obendrauf:

```bash
qemu-img create -f qcow2 -F qcow2 -b /storage/vms/kali-base.qcow2 \
  /storage/vms/kali-experiment.qcow2
```

- `-b <basis>` benennt das Backing-File.
- `-F qcow2` gibt das **Format der Basis** explizit an. Lass das nie weg: ein
  Overlay, dessen Basis-Format nicht festgeschrieben ist, ist eine bekannte
  Fehlerquelle, und neuere QEMU-Versionen verlangen `-F` ohnehin.
- Eine Größe gibst du beim Overlay **nicht** an — es erbt sie aus der Basis.

Booten tust du danach nur noch das Overlay. Die Basis bleibt unangetastet. Kaputt
experimentiert? Overlay wegwerfen, neu anlegen:

```bash
rm /storage/vms/kali-experiment.qcow2
qemu-img create -f qcow2 -F qcow2 -b /storage/vms/kali-base.qcow2 \
  /storage/vms/kali-experiment.qcow2
```

Und du sitzt wieder auf dem sauberen Basiszustand. Genau dieses Muster macht eine
Kali-Übung sicher (siehe [Kapitel 09](09-kali-vm-sicher.md)).

Zwei Regeln, die dir sonst Daten kosten:

- **Verschiebe oder lösche die Basis nie**, solange ein Overlay sie braucht. Das
  Overlay speichert nur den Pfad zur Basis; ist sie weg, ist das Overlay
  wertlos. `qemu-img info` zeigt den Backing-Pfad — verifiziere ihn vor dem
  Aufräumen.
- Willst du ein Overlay verselbstständigen (von der Basis loslösen), faltet
  `qemu-img commit` die Overlay-Änderungen **in die Basis** zurück, oder
  `qemu-img convert -O qcow2 overlay.qcow2 flach.qcow2` schreibt ein neues,
  eigenständiges Image ohne Backing-Kette. Letzteres ist auch der saubere Weg für
  ein Backup ([Kapitel 08](08-snapshots-backups.md)).

## Interne qcow2-Snapshots

qcow2 kann mehrere benannte Zustände in *einer* Datei halten — interne Snapshots.
Das sind dieselben Snapshots, die libvirt später über `virsh` verwaltet
([Kapitel 08](08-snapshots-backups.md)); hier siehst du das nackte Werkzeug
dahinter. Nur mit **heruntergefahrener** VM bedienen.

Einen Snapshot erstellen (`-c` = create):

```bash
qemu-img snapshot -c clean /storage/vms/kali.qcow2
```

Vorhandene Snapshots auflisten (`-l` = list):

```bash
qemu-img snapshot -l /storage/vms/kali.qcow2
```

Auf einen Snapshot zurückkehren (`-a` = apply):

```bash
qemu-img snapshot -a clean /storage/vms/kali.qcow2
```

Einen Snapshot löschen (`-d` = delete):

```bash
qemu-img snapshot -d clean /storage/vms/kali.qcow2
```

Interne Snapshots sind bequem, weil alles in einer Datei steckt. Der Preis: die
Datei wird größer und das Format komplexer, und im Dauerbetrieb sind die externen
libvirt-Snapshots besser handhabbar. Fürs Lernen am rohen Image ist der interne
Snapshot das Mittel der Wahl.

Wichtig, im Geist des Runbooks („No test, no claim"): Ein Snapshot ist **kein
Backup**. Er lebt in derselben Datei auf derselben Platte — geht die Datei kaputt,
sind alle Snapshots mit weg. Echte Backups behandelt [Kapitel 08](08-snapshots-backups.md).

## Ein Image mit QEMU benutzen

Wie du ein Image roh an die VM hängst, kennst du aus
[Kapitel 02](02-erstes-iso-booten.md): die virtio-Anbindung. Zur Erinnerung das
relevante Flag:

```bash
qemu-system-x86_64 -enable-kvm -m 4096 -smp 4 -cpu host -machine q35 \
  -drive file=/storage/vms/kali.qcow2,if=virtio,format=qcow2
```

`format=qcow2` immer ausschreiben. QEMU kann das Format zwar erraten, aber das
Erraten ist langsam und in manchen Konstellationen eine Sicherheitslücke — und
„Verify before trust" gilt auch für das eigene Werkzeug. Für ein raw-Image
entsprechend `format=raw`.

## Das Skript dazu

`make-disk.sh` bündelt all das: es legt ein qcow2 (oder raw) in `VM_DIR` an, setzt
auf btrfs vorher `chattr +C`, und kann auf Wunsch direkt ein Overlay über eine
Basis erzeugen.

Ein einfaches qcow2 mit 40 GiB:

```bash
./scripts/make-disk.sh kali 40G
```

Ein wegwerfbares CoW-Overlay über einer Basis:

```bash
./scripts/make-disk.sh kali-experiment 40G --backing kali-base.qcow2
```

Ein raw-Image, wenn du das Doppel-CoW lieber ganz vermeidest:

```bash
./scripts/make-disk.sh schnell 40G --format raw
```

Vollständige Synopsis:

```bash
./scripts/make-disk.sh NAME SIZE [--backing BASE] [--format qcow2|raw]
```

Das fertige Image bootest du dann mit [`run-iso.sh`](../scripts/run-iso.sh) (für
die Installation von einem ISO) oder [`run-vm.sh`](../scripts/run-vm.sh) (für eine
installierte Disk). Den Übergang zum dauerhaften, libvirt-verwalteten Betrieb —
inklusive Snapshots über `virsh` — behandeln [Kapitel 07](07-libvirt-virt-install.md)
und [Kapitel 08](08-snapshots-backups.md).
