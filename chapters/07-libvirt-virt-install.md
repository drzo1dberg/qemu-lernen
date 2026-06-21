# Von der Hand zu libvirt: virt-install, virsh, virt-manager

## Warum es zählt

In den Kapiteln [02](02-erstes-iso-booten.md) bis [06](06-uefi-secureboot-tpm.md) hast du VMs von Hand gestartet: ein langer `qemu-system-x86_64`-Aufruf mit zwei Dutzend Flags, jedes Mal neu getippt. Das war Absicht — so verstehst du, was unter der Haube passiert. Aber als Dauerbetrieb taugt es nicht. Die VM existiert nur, solange dein Terminal offen ist; nach einem Reboot ist alles weg; den Aufruf rekonstruierst du aus dem Shell-History-Gedächtnis; und zwei VMs, die sich `/dev/kvm` und das OVMF teilen, koordinierst du selbst.

libvirt ist die Antwort darauf. Es ist der Management-Daemon (`libvirtd` bzw. die moderneren Split-Daemons wie `virtqemud`), der eine VM als **persistente Definition** kennt — eine XML-Datei, die libvirt selbst verwaltet und die zur **einzigen Wahrheit** über die VM wird. Du definierst die VM einmal, dann startest, stoppst, snapshottest und autostartest du sie über `virsh` oder die GUI `virt-manager`, ohne den qemu-Aufruf je wieder zu sehen. libvirt baut ihn aus der XML zusammen und kümmert sich um Berechtigungen, Netzwerke und das pro-VM-beschreibbare OVMF_VARS.

Die Maxime aus dem Runbook gilt hier doppelt: *Understand before you disable*. Du hast die rohe CLI verstanden, also weißt du jetzt, **was** libvirt für dich tut — und kannst die generierte XML lesen statt ihr blind zu vertrauen (*Verify before trust*).

---

## qemu:///system vs. qemu:///session — und warum kein sudo

libvirt kennt zwei Verbindungs-URIs, und die Wahl ist keine Kosmetik:

- **`qemu:///session`** — eine pro-User-Instanz von libvirt. Läuft als dein User, ohne Root. Klingt bequem, hat aber Haken: kein Zugriff auf die System-NAT-Bridge `virbr0` (Gast-Netz nur als user-mode/slirp, siehe [Kapitel 04](04-netzwerk.md)), kein vernünftiges Autostart beim Boot, eigene isolierte Image-Pools. Für unsere Ziele zu eingeschränkt.
- **`qemu:///system`** — die systemweite Instanz, verwaltet vom `libvirtd`/`virtqemud`-Dienst als Root. Sie hat die `default`-NAT-Bridge, kann VMs beim Hochfahren des Hosts automatisch starten und sieht die System-Storage-Pools (`default`, `pool`).

Auf diesem Host ist die Wahl klar `qemu:///system`. **Und trotzdem kein `sudo`:** Du bist Mitglied der Gruppe `libvirt`, und die libvirt-Policy lässt Gruppenmitglieder den System-Daemon ohne Root-Eskalation ansprechen. Genau deshalb funktioniert `virsh -c qemu:///system list` als dein normaler User. Falls ein Befehl dennoch nach Root verlangt, bist du wahrscheinlich nicht (mehr) in der Gruppe — ab- und wieder anmelden, dann `id -nG` prüfen (siehe [Kapitel 01](01-host-voraussetzungen.md)).

In diesem Repo ist die URI als Config-Variable `LIBVIRT_URI` hinterlegt (Default `qemu:///system`). Alle Skripte sprechen libvirt damit an:

```bash
virsh -c "$LIBVIRT_URI" list --all
# entspricht hier:
virsh -c qemu:///system list --all
```

Setz dir `export LIBVIRT_URI=qemu:///system` in die Shell (oder verlass dich auf den Default in `config.env`), dann musst du `-c` nicht jedes Mal tippen. `virt-manager` fragt die Verbindung beim ersten Start ab — wähle dort „QEMU/KVM" (das ist `qemu:///system`), nicht „QEMU/KVM User session".

---

## virt-install: das Grundgerüst, Flag für Flag

`virt-install` ist das Werkzeug, das eine VM **erstmalig definiert und gleich installiert**. Es nimmt dieselben Bausteine, die du in der rohen CLI von Hand gesetzt hast, und übersetzt sie in eine libvirt-XML. Hier das Grundgerüst, mit der Abbildung von der rohen qemu-Flag zur libvirt-Option:

```bash
virt-install \
  --connect "$LIBVIRT_URI" \
  --name kali \
  --memory 4096 \
  --vcpus 4 \
  --cpu host-passthrough \
  --machine q35 \
  --boot uefi \
  --osinfo kalilinux2024.1 \
  --disk path="$VM_DIR/kali.qcow2",size=40,format=qcow2,bus=virtio \
  --network network="$NET_ISOLATED",model=virtio \
  --graphics spice,gl.enable=yes \
  --video virtio \
  --channel spicevmc \
  --sound none \
  --cdrom "$ISO_DIR/kali.iso"
```

| libvirt-Option | Rohe qemu-Entsprechung (Kapitel 02–06) | Bedeutung |
|---|---|---|
| `--connect "$LIBVIRT_URI"` | — | gegen den System-Daemon, kein sudo |
| `--name kali` | (im qemu-Aufruf nur `-name`) | Name der persistenten Definition |
| `--memory 4096` | `-m 4096` | RAM in MiB — 4 GiB ist hier der sichere Default (15 GiB Host-RAM) |
| `--vcpus 4` | `-smp 4` | vCPUs (Host hat 16 Kerne) |
| `--cpu host-passthrough` | `-cpu host` | Gast sieht alle CPU-Features inkl. AMD-V → KVM-Tempo |
| `--machine q35` | `-machine q35` | moderne Chipsatz-Topologie (PCIe), nicht das alte i440fx |
| `--boot uefi` | das pflash-Paar mit `$OVMF_CODE` + Kopie von `$OVMF_VARS_TEMPLATE` | libvirt wählt die UEFI-Firmware selbst und legt die beschreibbare VARS-Kopie pro VM an ([Kapitel 06](06-uefi-secureboot-tpm.md)) |
| `--osinfo kalilinux2024.1` | — | Profil aus der osinfo-DB; setzt sinnvolle Defaults (Treiber, Uhr) |
| `--disk path=...,bus=virtio` | `-drive file=...,if=virtio,format=qcow2` | qcow2-Image, paravirtualisierter virtio-Bus |
| `--network network=...,model=virtio` | `-nic`/NAT-Bridge | hängt die VM an ein **benanntes libvirt-Netz** (siehe [Kapitel 04](04-netzwerk.md)) |
| `--graphics spice,gl.enable=yes` | `-display spice-app,gl=on` | SPICE-Server mit OpenGL für virgl-3D ([Kapitel 05](05-grafik-und-desktop.md)) |
| `--video virtio` | `-device virtio-vga-gl` | virtio-GPU statt emulierter Grafik |
| `--channel spicevmc` | (vdagent-Kanal) | Kanal für spice-vdagent: Clipboard, Auto-Resize |
| `--sound none` | (kein Audio) | keine emulierte Soundkarte — fürs Lernen unnötig |
| `--cdrom "$ISO_DIR/kali.iso"` | `-cdrom ... -boot d` | Installations-ISO, von dem zuerst gebootet wird |

`--osinfo` (ältere Schreibweise `--os-variant`) ist mehr als Kosmetik: es zieht aus der `libosinfo`-Datenbank passende Defaults für Treiber, Taktquelle und Geräte. Welche Profile dein System kennt, listet:

```bash
osinfo-query os | grep -i kali     # exakter Kali-Name
osinfo-query os | grep -i arch     # fuer CachyOS -> archlinux
```

Findet sich kein exakter Treffer, ist ein naher Verwandter ein vernünftiger Fallback (Kali ist Debian-basiert → `debiantrixie`/`debian12`; CachyOS ist Arch-basiert → `archlinux`). Die Skripte dieses Repos ermitteln das selbst und fallen geordnet zurück, statt zu raten.

Eine Eigenheit, die zu *Reversible beats permanent* passt: `virt-install` startet nach dem Definieren standardmäßig sofort den Installer und öffnet die Grafik-Konsole (über `virt-viewer`). Willst du nur die Definition anlegen, ohne zu installieren, hängst du `--print-xml` an (zeigt die XML, ohne etwas zu tun) — gut, um vor dem ersten echten Lauf zu prüfen, was libvirt bauen würde.

---

## virsh: die Kernbefehle für den Alltag

`virsh` ist die libvirt-Shell. Nach dem Definieren brauchst du `virt-install` selten wieder — der Alltag läuft über `virsh`. Die Befehle, die du wirklich täglich nutzt (alle mit `-c "$LIBVIRT_URI"`, hier der Knappheit halber weggelassen — setz die URI in die Umgebung):

```bash
virsh list                       # laufende VMs
virsh list --all                 # alle, auch heruntergefahrene
virsh start kali                 # VM starten
virsh shutdown kali              # sauberes ACPI-Herunterfahren (Gast reagiert)
virsh reboot kali                # sauberer Neustart
virsh destroy kali               # harter "Stecker ziehen" -- NICHT loeschen!
virsh console kali               # serielle Konsole (bei textbasierten Gaesten)
virsh autostart kali             # beim Host-Boot mitstarten
virsh autostart --disable kali   # Autostart wieder ausschalten
virsh dumpxml kali               # die definierende XML ansehen (die Wahrheit)
virsh edit kali                  # XML im $EDITOR bearbeiten, mit Validierung
virsh dominfo kali               # Status, RAM, vCPUs auf einen Blick
```

Drei Stolpersteine, die das Runbook-Denken auflöst:

1. **`destroy` löscht nicht.** Der Name ist irreführend. `virsh destroy` ist das harte Ausschalten (Stecker ziehen) einer laufenden VM — die Definition und das Disk-Image bleiben. Zum dauerhaften Entfernen einer VM dient `virsh undefine` (das Aufräumen samt NVRAM und Storage behandelt [Kapitel 12](12-betrieb-und-wartung.md)). Im Normalfall willst du `shutdown`, nicht `destroy`; `destroy` nur, wenn der Gast hängt.

2. **Die XML ist die Wahrheit, nicht dein Gedächtnis.** Willst du wissen, an welchem Netz eine VM hängt oder welche Firmware sie nutzt, lies `virsh dumpxml`. Willst du etwas ändern (mehr RAM, anderes Netz), nutz `virsh edit` — es validiert die XML vor dem Speichern und schützt dich vor kaputten Definitionen. Änderungen wirken meist erst nach dem nächsten Start.

3. **Persistent vs. transient.** Eine mit `virt-install`/`virsh define` angelegte VM ist *persistent* — sie überlebt Reboots und taucht in `list --all` auf. (Die rohen Runner aus [Kapitel 02](02-erstes-iso-booten.md)/05 erzeugen dagegen gar keine libvirt-Definition; sie laufen außerhalb von libvirt.) Autostart aktivierst du gezielt pro VM — nicht für alle gleichzeitig, sonst frisst dich beim Boot das RAM-Budget des Hosts auf (15 GiB, siehe [Kapitel 12](12-betrieb-und-wartung.md)).

---

## virt-manager: die GUI für dazwischen

`virt-manager` ist die grafische Oberfläche über genau derselben libvirt-API. Sie ist kein Ersatz für `virsh`, sondern bequem für Dinge, die man lieber sieht als tippt: die Grafik-Konsole einer VM öffnen, im laufenden Betrieb Geräte hinzufügen, die Performance-Graphen anschauen, oder eben durch die XML klicken statt sie zu editieren. Auf dem GNOME/Wayland-Host startet sie problemlos.

Wichtig zur Orientierung: Was du in `virt-manager` klickst, landet in **derselben XML**, die `virsh dumpxml` zeigt. GUI und CLI sind zwei Sichten auf dieselbe Wahrheit — du kannst eine VM per Skript anlegen und sie dann in der GUI öffnen, oder umgekehrt. Achte beim ersten Start nur darauf, dass `virt-manager` mit „QEMU/KVM" (= `qemu:///system`) verbunden ist, nicht mit der User-Session, sonst siehst du die system-definierten VMs nicht.

---

## Das Skript dazu

Du musst den langen `virt-install`-Aufruf nicht selbst zusammenbauen — die beiden Installations-Rezepte dieses Repos tun das mit den geprüften Flags für QEMU 10.0.8 / libvirt 11.3:

- [`../scripts/install-kali.sh`](../scripts/install-kali.sh) legt die Kali-VM an: UEFI, virtio, SPICE+virtio-gpu und — als Sicherheits-Default — am **isolierten** Netz (`forward mode none`, siehe [Kapitel 04](04-netzwerk.md)). Existiert das isolierte Netz noch nicht, weist das Skript auf `net-isolated.sh create` hin. Die Hintergründe zum sicheren Kali-Betrieb stehen in [Kapitel 09](09-kali-vm-sicher.md).

```bash
# Kali mit den Defaults (isoliertes Netz, 4 GiB, 4 vCPUs, 40G-Disk):
./scripts/install-kali.sh --name kali --ram 4096 --cpus 4 --disk-size 40G --net isolated
```

- [`../scripts/install-cachyos.sh`](../scripts/install-cachyos.sh) legt die CachyOS-VM an: UEFI **plus swtpm TPM 2.0** ([Kapitel 06](06-uefi-secureboot-tpm.md)), virtio überall, virtio-gpu mit virgl-3D, SPICE und das **NAT**-Netz `default` (Daily-Driver). Mit `--share HOSTDIR` hängt es zusätzlich einen virtiofs-Ordner ein (dazu mehr in [Kapitel 11](11-wie-zuhause-provisioning.md)). Details zur VM in [Kapitel 10](10-cachyos-vm.md).

```bash
# CachyOS mit Default-NAT und einem Shared-Folder:
./scripts/install-cachyos.sh --name cachyos --ram 4096 --cpus 4 --disk-size 60G --share /storage/workspace01
```

Beide Skripte sprechen libvirt über `$LIBVIRT_URI` an, brauchen also kein `sudo`, und legen das Disk-Image in `$VM_DIR` (`/storage/vms`) an. Nach der Installation gehört der Alltag wieder `virsh` — und der erste Schritt vor jeder riskanten Übung ist ein Snapshot, siehe [Kapitel 08](08-snapshots-backups.md).
