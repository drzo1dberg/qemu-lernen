# Die Kali-VM sicher betreiben

**Warum es zählt:** Kali ist keine gewöhnliche Distribution, sondern ein gebündeltes Offensiv-Arsenal — Scanner, Exploits, Cracking-Tools, Paketgeneratoren. Eine Kali-VM ist deshalb gleichzeitig dein Werkzeugkasten und dein größtes Risiko: Vieles darin sendet aktiv Pakete, einiges davon stammt aus Quellen, denen du nicht blind vertraust, und ein Tippfehler im falschen Tool zielt schnell auf dein eigenes Netz statt auf das Übungsziel. Die Hygiene rund um die VM entscheidet, ob das ein kontrolliertes Labor bleibt oder zur Gefahr für deinen Host und dein LAN wird. Die Maximen aus dem Runbook gelten hier wörtlich: **Isolation als Default**, **Snapshot vor jedem Risiko**, **reversibel statt permanent**, und nichts wird angeklemmt, das man nicht verstanden hat.

## Das Bedrohungsmodell ehrlich benennen

Bevor du Regeln befolgst, kläre, wogegen sie schützen. Drei realistische Szenarien:

- **Tool zielt versehentlich nach Hause.** Ein Scan mit falschem Zielbereich, ein Tool das standardmäßig das lokale Subnetz absucht — und plötzlich klopfst du an deinem eigenen Router oder den Geräten im LAN. Das isolierte Netz nimmt dir diese Möglichkeit komplett, statt dich auf Disziplin zu verlassen.
- **Kompromittierter Gast greift den Host an.** Wer offensiv arbeitet, lädt fremden Code in den Gast. Geteilte Ordner, ein gemeinsamer Clipboard-Kanal und Host-Mounts sind dann genau die Brücken, über die etwas vom Gast zurück auf den Host wandert. Jede dieser Brücken, die du nicht baust, ist ein Angriffsweg weniger.
- **Eigene Fehler.** Ein kaputtes Update, eine versehentlich gelöschte Konfiguration, eine Übung, die den Gast in einen unbrauchbaren Zustand fährt. Dagegen hilft kein Netz, sondern ein sauberer Snapshot, zu dem du in Sekunden zurückkehrst.

Gegen jedes dieser Szenarien steht ein konkretes Mittel. Die folgenden Abschnitte sind diese Mittel, nicht Folklore.

## Isoliertes Netz als Default

Kali gehört in ein Netz mit `forward mode='none'`: keine NAT-Route, kein Weg ins Internet, kein Weg ins LAN. Der Gast sieht nur sich selbst (und, falls du es willst, andere VMs im selben isolierten Netz — ein Übungsziel daneben ist genau der Sinn). Das ist die Standard-Einstellung, nicht die Ausnahme: `install-kali.sh` hängt die VM ohne weiteres Zutun ans isolierte Netz, weil ein Sicherheits-Default nur dann einer ist, wenn man ihn nicht aktiv einschalten muss.

Die Mechanik dahinter und die Abgrenzung zu user-mode und NAT steht in [Kapitel 04](04-netzwerk.md). Hier nur die Konsequenz: Mit `forward mode='none'` kann der Gast keine Pakete an deinen Router, deine NAS oder dein Smartphone schicken, weil es schlicht keine Route gibt. Du verlässt dich nicht darauf, dass jedes Tool brav konfiguriert ist — du nimmst ihm die physische Möglichkeit.

Das Netz legst du einmal an, bevor du installierst:

```bash
./scripts/net-isolated.sh create
./scripts/net-isolated.sh status
```

`status` zeigt dir per `net-info`, dass das Netz aktiv ist und auf Autostart steht. Stoppen oder ganz entfernen kannst du es später mit `stop` bzw. `destroy` — letzteres fragt vorher nach, weil es das Netz auch aus libvirt entfernt.

## Updates nur im kurzen NAT-Fenster

Ein abgeschotteter Gast kann sich nicht aktualisieren — und Kali ohne Updates ist über Wochen kein gutes Arsenal. Der Kompromiss ist ein **kurzes, bewusstes NAT-Fenster**: VM herunterfahren, Netz-Interface temporär auf das NAT-Netz `default` umstellen, hochfahren, `apt update && apt full-upgrade`, herunterfahren, zurück aufs isolierte Netz. Internet ist an, solange du es brauchst, und sonst nie.

```bash
# VM aus, dann das Interface auf das NAT-Netz haengen (live editierbar mit virsh):
virsh -c qemu:///system shutdown kali
# Interface-Quelle im XML auf NET_DEFAULT (default) umstellen, z.B. via:
virsh -c qemu:///system edit kali
#   <interface type='network'> ... <source network='default'/> ...
virsh -c qemu:///system start kali
# Im Gast: sudo apt update && sudo apt full-upgrade
# Danach wieder herunterfahren und die Quelle zurueck auf 'isolated' setzen.
```

`-c qemu:///system` ist Pflicht, weil die VMs im System-libvirt leben, nicht in der Session — Details dazu in [Kapitel 07](07-libvirt-virt-install.md). Da du in der Gruppe `libvirt` bist, brauchst du dafür kein `sudo`. Wer das Fenster lieber von vornherein vermeidet, installiert Kali einmal über das NAT-Netz (`--net default`), aktualisiert, und stellt danach dauerhaft auf isoliert um — aber das verschiebt nur, wann das Fenster offen ist. Wichtig bleibt: isoliert ist der Ruhezustand, NAT ist die Ausnahme mit Ablaufdatum.

## Keine Brücken zum Host

Jede Komfortfunktion zwischen Host und Gast ist ein Datenpfad in beide Richtungen. Bei Kali wiegt das schwerer als bei einem Daily-Driver:

- **Geteilte Ordner (virtiofs) gehören nicht in die Kali-VM.** Was du im Gast tust, soll im Gast bleiben. Ein virtiofs-Share zu `/storage` oder `/home` wäre genau der Weg, über den ein kompromittierter Gast deine echten Dateien erreicht. Shared Folders sind ein Feature der CachyOS-VM (siehe [Kapitel 10](10-cachyos-vm.md)), nicht der Kali-VM.
- **Clipboard mit Bedacht.** Der spice-vdagent-Clipboard-Kanal ist bequem, überträgt aber unsichtbar in beide Richtungen. Ein kopierter Exploit-String oder ein Payload, der versehentlich auf dem Host landet, ist real. Wenn du Clipboard nutzt, dann wissend — und nicht für die Übergabe von allem, was gerade markiert ist. Wie SPICE und der vdagent funktionieren, steht in [Kapitel 05](05-grafik-und-desktop.md).
- **Kein USB-Durchreichen ohne Grund.** Ein durchgereichter USB-Stick ist eine direkte physische Brücke. Nur anstecken, was du auch verlieren würdest.

Die Faustregel: Standardmäßig ist die Kali-VM eine Box ohne Türen nach außen. Jede Tür, die du aufmachst, machst du einzeln, bewusst und wieder zu.

## Snapshot vor jeder Übung

Ein Snapshot ist dein Undo-Knopf. Vor jeder ernsthaften Übung, jedem fremden Tool, jedem riskanten Eingriff machst du einen — und kehrst hinterher zurück, statt einen verschmutzten Zustand mitzuschleppen. Das ist exakt der Runbook-Reflex „erst sichern, dann anfassen", übertragen auf VMs. Die Mechanik (intern vs. extern, mit oder ohne RAM-State) steht in [Kapitel 08](08-snapshots-backups.md); hier zählt die Disziplin.

Der wichtigste Snapshot ist der allererste: ein sauber installiertes, einmal aktualisiertes Kali, bevor du irgendetwas damit tust. Nenne ihn `clean`. Zu diesem Zustand kehrst du immer wieder zurück.

```bash
./scripts/snapshot.sh create kali clean
# ... arbeiten, Tools testen, Uebung durchziehen ...
./scripts/snapshot.sh revert kali clean
```

Denk an die Trennung aus dem Runbook: **ein Snapshot ist kein Backup.** Er liegt im selben Image auf derselben Platte. Wenn dir Kali als Werkzeugkasten wichtig ist, sichere das Image zusätzlich nach VM-Stopp mit `qemu-img convert` — auch das in [Kapitel 08](08-snapshots-backups.md).

## Wegwerfbare CoW-Overlays für Experimente

Wenn eine Übung den Gast absehbar zerlegt, willst du ihn nicht erst aufwendig zurückrollen müssen — du willst ihn wegwerfen. qcow2-Backing-Files machen das billig: Ein Overlay legt sich über ein unveränderliches Basis-Image, alle Schreibzugriffe landen nur im Overlay, das Basis-Image bleibt unberührt. Nach der Übung löschst du das Overlay und das saubere Kali ist wieder da, ohne Revert, ohne Risiko fürs Original. Das Konzept im Detail steht in [Kapitel 03](03-disk-images-qcow2.md).

```bash
# Einmal ein sauberes Basis-Image als Vorlage behalten (read-only behandeln),
# dann pro Experiment ein wegwerfbares Overlay daraufsetzen:
./scripts/make-disk.sh kali-experiment 0 --backing kali.qcow2
# Das Overlay liegt in VM_DIR (/storage/vms). Nach dem Experiment einfach loeschen.
```

Auf der btrfs-Platte unter `/storage/vms` setzt `make-disk.sh` automatisch `chattr +C` auf das Image-Verzeichnis, damit qcow2 und btrfs sich nicht gegenseitig mit doppeltem Copy-on-Write fragmentieren — der Hintergrund dazu in [Kapitel 03](03-disk-images-qcow2.md).

## Nicht als root arbeiten

Modernes Kali legt beim Login bereits einen unprivilegierten Benutzer an statt dich als root anzumelden — das ist Absicht, halte dich daran. Offensive Tools laufen erstaunlich oft auch ohne root, und wo `sudo` wirklich nötig ist (roher Socket, Raw-Capture), nutzt du es punktuell statt durchgehend root zu sein. Ein Tool, das fremde Pakete oder Eingaben verarbeitet, hat als root den vollen Zugriff auf den ganzen Gast; als normaler Nutzer trifft ein Fehler nur dein Home. Das ist dieselbe Logik wie auf dem Host, nur dass der „Schaden" hier ein wegwerfbarer Gast ist — ein Grund mehr, die Gewohnheit beizubehalten, nicht sie fallenzulassen.

## Der Ablauf von null bis Übung

So setzt du die Kali-VM von Grund auf sicher auf und arbeitest reproduzierbar damit:

```bash
# 1. Isoliertes Netz anlegen (einmalig), damit die VM beim Anlegen schon abgeschottet ist.
./scripts/net-isolated.sh create

# 2. Kali-ISO laden und VERIFIZIEREN (sha256, GPG wo moeglich) -- Pflicht, nicht optional.
./scripts/download-isos.sh kali

# 3. Kali installieren: UEFI, virtio, SPICE+virtio-gpu, isoliertes Netz per Default.
./scripts/install-kali.sh --name kali

# 4. Im Gast einmal aktualisieren (kurzes NAT-Fenster, siehe oben), dann zurueck zu isoliert.

# 5. Sauberen Ausgangszustand sichern.
./scripts/snapshot.sh create kali clean

# 6. Arbeiten -- und nach der Uebung in den sauberen Zustand zurueck.
./scripts/snapshot.sh revert kali clean
```

Schritt 2 ist kein Beiwerk: Eine offensive Distribution aus unverifizierter Quelle zu installieren stellt das ganze Sicherheitsmodell auf den Kopf. **Verify before trust** beginnt beim ISO — `download-isos.sh` erzwingt die Prüfung, und du solltest die angezeigten Prüfsummen und Signaturen tatsächlich gegen die offizielle Kali-Website abgleichen, statt der Ausgabe blind zu glauben.

## Faustregeln

1. Isoliert ist der Ruhezustand der Kali-VM, NAT die Ausnahme mit Ablaufdatum. Updates leben in einem kurzen Fenster, nicht in einer Dauerleitung.
2. Jede Brücke zum Host (Shared Folder, Clipboard, USB) ist ein Angriffsweg. Baue nur die, die du brauchst, bewusst und einzeln.
3. Vor jeder Übung ein Snapshot, nach jeder Übung ein Revert. Der erste Snapshot heißt `clean` und ist heilig.
4. Was kaputtgehen darf, ist ein wegwerfbares CoW-Overlay — kein Eingriff am Basis-Image.
5. Ein Snapshot ist kein Backup. Liegt das Werkzeug-Image dir am Herzen, sichere es zusätzlich nach VM-Stopp.
6. Nicht als root arbeiten. `sudo` punktuell, wo es sein muss, nie als Grundzustand.
7. Das ISO wird verifiziert, nicht geglaubt. Verify before trust beginnt vor der Installation.

## Das Skript dazu

Vier Skripte spielen für die Kali-VM zusammen. In der Reihenfolge des Ablaufs:

```bash
# Isoliertes Netz verwalten:
./scripts/net-isolated.sh create

# Kali-ISO laden und verifizieren:
./scripts/download-isos.sh kali

# Kali per virt-install aufsetzen (isoliertes Netz per Default):
./scripts/install-kali.sh --name kali

# Sauberen Zustand sichern und spaeter zuruecksetzen:
./scripts/snapshot.sh create kali clean
./scripts/snapshot.sh revert kali clean
```

Details zu den Optionen: [`net-isolated.sh`](../scripts/net-isolated.sh) (`create|start|stop|destroy|status`), [`download-isos.sh`](../scripts/download-isos.sh) (`{kali|cachyos} [--url URL] [--no-verify]`), [`install-kali.sh`](../scripts/install-kali.sh) (`[--name kali] [--ram MB] [--cpus N] [--disk-size 40G] [--net isolated|default] [--iso PATH]`) und [`snapshot.sh`](../scripts/snapshot.sh) (`{create|list|revert|delete} VM [SNAPNAME]`). Die wegwerfbaren Overlays kommen aus [`make-disk.sh`](../scripts/make-disk.sh) (`NAME SIZE [--backing BASE] [--format qcow2|raw]`).
