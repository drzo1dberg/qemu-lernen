# Mentales Modell: QEMU, KVM, libvirt, virt-manager

**Warum es zählt:** Wer mit Virtualisierung anfängt, wirft vier Namen in einen Topf
— QEMU, KVM, libvirt, virt-manager — und behandelt sie als ein einziges,
undurchschaubares Stück Software. Solange dieses Modell fehlt, ist jede
Fehlermeldung Magie und jeder Tutorial-Befehl Aberglaube: man kopiert Flags, ohne
zu wissen, welche Schicht sie betreffen. Sobald die Schichten klar sind, liest sich
eine 15-zeilige `qemu-system-x86_64`-Kommandozeile wie ein Satz, und eine
libvirt-XML ist nur noch dieselbe Information in einer anderen Form. Dieses Kapitel
baut genau dieses Modell. Es ist die einzige rein theoretische Etappe; ab
[Kapitel 02](02-erstes-iso-booten.md) wird gebootet.

## Die vier Schichten

Die Werkzeuge stapeln sich von unten nach oben. Jede Schicht hat genau eine
Aufgabe und delegiert den Rest nach unten.

| Schicht | Was es ist | Wo es läuft |
|---|---|---|
| **KVM** | Kernel-Modul, das die CPU-Virtualisierung (AMD-V/`svm`) freischaltet | Kernel |
| **QEMU** | Emulator/Virtualisierer: baut die virtuelle Maschine, treibt die Geräte | Userspace |
| **libvirt** | Management-Daemon + stabile API über laufende und definierte VMs | Userspace (Daemon `libvirtd`) |
| **virsh / virt-install / virt-manager** | Clients, die mit libvirt reden | Userspace (CLI/GUI) |

### KVM — die Beschleunigung im Kernel

KVM (Kernel-based Virtual Machine) ist ein Kernel-Modul. Es macht aus den
Virtualisierungs-Befehlen, die moderne CPUs in Hardware können, eine nutzbare
Schnittstelle (`/dev/kvm`). Auf diesem Host heißt das Feature **AMD-V** und taucht
als Flag `svm` in `/proc/cpuinfo` auf; bei Intel hieße es `vmx`. Ohne dieses
CPU-Feature und das geladene Modul (`kvm_amd`) gibt es keine Beschleunigung —
QEMU müsste dann jede einzelne Gast-Instruktion in Software nachbilden, was eine
VM um den Faktor 10 bis 20 verlangsamt.

KVM allein tut nichts Sichtbares. Es hat keine Kommandozeile, keine
Konfiguration, kein Fenster. Es ist der Motor, nicht das Auto. Man spricht es
ausschließlich über QEMU an. Genau deshalb genügt es, KVM einmal zu prüfen
(`/dev/kvm` da, beschreibbar, Modul geladen) und sich danach nicht weiter darum zu
kümmern — siehe [Kapitel 01](01-host-voraussetzungen.md).

### QEMU — der Virtualisierer im Userspace

QEMU ist das eigentliche Programm, das eine virtuelle Maschine erzeugt. Es baut
das Mainboard (`-machine q35`), bestückt es mit virtuellen CPUs (`-smp`), RAM
(`-m`), Platten, Netzwerkkarten und Grafik, und führt den Gast aus. QEMU kann das
auf zwei Arten:

- **Reine Emulation:** QEMU bildet eine fremde CPU komplett in Software nach
  (etwa ARM auf einem x86-Host). Korrekt, aber langsam.
- **Virtualisierung mit KVM:** Läuft der Gast auf derselben Architektur wie der
  Host (x86-64 auf x86-64), reicht QEMU die Gast-Instruktionen über `/dev/kvm`
  direkt an die CPU durch. Das ist nahezu native Geschwindigkeit. Eingeschaltet
  wird das mit dem Flag `-enable-kvm`.

In diesem Repo geht es ausschließlich um den zweiten Fall: x86-64-Gäste auf einem
x86-64-Host, mit KVM. QEMU ist hier also der **Virtualisierer**, nicht der
Emulator. Diese Unterscheidung erklärt auch den Namen `qemu-system-x86_64`: das
ist die QEMU-Variante, die eine vollständige x86-64-Maschine („system") aufbaut.

### libvirt — der Verwalter

QEMU direkt aufzurufen ist hervorragend zum Lernen und mühsam im Alltag: Die
Kommandozeile ist lang, der Prozess verschwindet beim Schließen des Terminals, und
nichts merkt sich, wie die VM beim nächsten Mal aussehen soll. Genau diese Lücke
füllt libvirt.

libvirt ist ein Daemon (`libvirtd` bzw. die moderneren modularen Dienste wie
`virtqemud`) mit einer stabilen API. Es verwaltet **persistente Definitionen** von
VMs als XML, startet QEMU-Prozesse im Hintergrund, kümmert sich um Netzwerke,
Storage-Pools, Autostart und Snapshots. Die XML-Definition ist dabei die einzige
Wahrheit: Was dort steht, baut libvirt beim Start in die passende
QEMU-Kommandozeile um. Man konfiguriert also nicht mehr Flags, sondern eine
Beschreibung der Maschine — und libvirt übersetzt.

Auf diesem Host läuft libvirt als **System-Instanz** (`qemu:///system`), nicht als
Session-Instanz pro Benutzer. Weil der Benutzer in der Gruppe `libvirt` ist, klappt
das ohne `sudo`. Alle Skripte in diesem Repo sprechen libvirt deshalb mit
`-c qemu:///system` an (die URI steckt in der Variablen `LIBVIRT_URI` aus
`config.env`). Details dazu in [Kapitel 07](07-libvirt-virt-install.md).

### virsh, virt-install, virt-manager — die Clients

libvirt selbst hat keine Benutzeroberfläche; es hat eine API. Was man als Mensch
bedient, sind Clients, die diese API ansprechen:

- **`virsh`** — die zentrale Kommandozeile. `virsh list`, `virsh start`,
  `virsh shutdown`, `virsh dumpxml`, `virsh edit`, `virsh autostart`,
  `virsh console`. Das Schweizer Messer für den Betrieb.
- **`virt-install`** — ein Generator. Aus einem Schwung Flags erzeugt er die
  XML-Definition einer neuen VM und startet die Installation. Man benutzt ihn
  einmal pro VM, danach lebt die Definition in libvirt.
- **`virt-manager`** — die grafische Oberfläche. Dieselbe API, nur mit Fenstern
  und Konsolen-Tab. Bequem, aber nichts, was `virsh` nicht auch kann.

Alle drei reden mit demselben Daemon. Was `virt-manager` klickt, kann `virsh`
tippen, und beide schreiben in dieselbe XML. Es gibt keine „virt-manager-VMs" und
keine „virsh-VMs" — es gibt nur libvirt-VMs mit verschiedenen Fernbedienungen.

## Das Verhältnis der Schichten

So greift alles ineinander, wenn eine VM läuft:

```
virt-manager / virsh / virt-install   (Clients, sprechen die libvirt-API)
            |
        libvirt (libvirtd)            (Daemon: XML -> QEMU-Kommandozeile, Lifecycle)
            |
   qemu-system-x86_64                 (ein Prozess pro VM, baut die Maschine)
            |
         KVM (/dev/kvm)               (Kernel-Modul, CPU-Beschleunigung via AMD-V)
            |
       AMD-CPU (svm)                  (Hardware-Virtualisierung)
```

Wichtig ist die Erkenntnis: **libvirt ist optional, KVM und QEMU sind es nicht.**
Man kann QEMU komplett ohne libvirt fahren — eine nackte Kommandozeile, ein
Prozess, fertig. Genau das tun die Lern-Skripte
[`../scripts/run-iso.sh`](../scripts/run-iso.sh) und
[`../scripts/run-vm.sh`](../scripts/run-vm.sh). Umgekehrt kann libvirt nicht ohne
QEMU, und QEMU liefert ohne KVM nur die langsame Emulation.

## Erst die rohe CLI, dann libvirt

Dieses Repo lehrt bewusst in dieser Reihenfolge: zuerst die rohe
`qemu-system-x86_64`-Kommandozeile, danach libvirt. Das ist kein Umweg, sondern die
kürzere Strecke zum Verständnis.

- **Die rohe CLI zeigt die Bausteine.** Jedes Flag ist ein Bauteil der virtuellen
  Maschine: `-m` der RAM, `-smp` die Kerne, `-drive` die Platte, `-nic` das
  Netz, `-device virtio-vga-gl` die Grafik. Wer einmal eine VM von Hand
  zusammengesteckt hat, weiß danach, was eine libvirt-XML beschreibt — denn die
  XML ist nur eine andere Schreibweise derselben Bauteile.
- **libvirt ist für den Dauerbetrieb.** Persistente Definitionen, Autostart,
  saubere Netzwerke, Snapshots, GUI: alles, was man für sichere VMs im Alltag
  braucht, liefert libvirt. Aber es verbirgt die Bausteine hinter Abstraktionen.
  Wer mit libvirt anfängt, lernt Abstraktionen über etwas, das er noch nicht
  kennt.

Das deckt sich mit der Maxime aus dem Runbook: **Verstehen, bevor man abschaltet
oder automatisiert.** Die rohe CLI ist das Verstehen, libvirt die Automatisierung.
Deshalb kommt in [Kapitel 02](02-erstes-iso-booten.md) zuerst das Booten von Hand,
und erst in [Kapitel 07](07-libvirt-virt-install.md) der Umstieg auf
`virt-install` und `virsh`.

## Grundbegriffe

Ein paar Vokabeln, die ab hier vorausgesetzt werden:

- **Host und Gast.** Der **Host** ist diese physische Debian-Maschine, auf der
  alles läuft. Ein **Gast** ist eine VM, die darauf läuft (später: Kali,
  CachyOS). Geräte und Treiber gibt es auf beiden Seiten — entscheidend ist
  immer, von welcher Seite man redet.
- **Hypervisor, Typ 1 und Typ 2.** Ein Hypervisor ist die Schicht, die VMs von
  der echten Hardware trennt. **Typ 1** läuft direkt auf der Hardware (ESXi,
  Xen). **Typ 2** läuft als Programm in einem normalen Betriebssystem
  (VirtualBox). KVM+QEMU ist der interessante Zwitter: KVM macht den
  Linux-Kernel selbst zum Hypervisor (Typ-1-artige Performance), während QEMU
  als gewöhnlicher Userspace-Prozess läuft (Typ-2-artige Bedienung). In der
  Praxis bekommt man so native Geschwindigkeit ohne ein dediziertes
  Hypervisor-Betriebssystem.
- **Paravirtualisiert (virtio) vs. emuliert.** QEMU kann einem Gast ein Gerät auf
  zwei Arten anbieten. **Emuliert** heißt: QEMU tut so, als wäre es eine real
  existierende Hardware (etwa eine Intel-e1000-Netzkarte), damit der Gast seinen
  vorhandenen Treiber benutzen kann. Das ist maximal kompatibel und vergleichsweise
  langsam, weil jeder Zugriff durch eine Hardware-Nachbildung läuft.
  **Paravirtualisiert** heißt: Gast und QEMU einigen sich auf eine speziell für
  Virtualisierung gebaute Schnittstelle — **virtio**. Der Gast weiß, dass er
  virtualisiert ist, und spart sich den Umweg über die Hardware-Illusion. virtio
  gibt es für Platte (`virtio-blk`/`virtio-scsi`), Netz (`virtio-net`), Grafik
  (`virtio-gpu`) und mehr. Es ist schneller und die Standardwahl, sobald der Gast
  virtio-Treiber mitbringt — Linux tut das seit Jahren. Deshalb benutzen alle
  Skripte in diesem Repo durchgängig virtio.
- **SPICE vs. VNC.** Beides sind Protokolle, um den Bildschirm einer VM auf dem
  Host anzuzeigen. **VNC** ist der kleinste gemeinsame Nenner: ein Bild und
  Tastatur/Maus, mehr nicht. **SPICE** kann mehr — gemeinsame Zwischenablage
  zwischen Host und Gast, automatische Anpassung der Auflösung, USB-Weiterleitung
  und, mit virtio-gpu, 3D-Beschleunigung. Für grafische Desktops ist SPICE
  deshalb die bessere Wahl; das vertieft [Kapitel 05](05-grafik-und-desktop.md).

## Das Skript dazu

Bevor man die erste VM baut, prüft man, ob der Host alle vier Schichten
mitbringt: das CPU-Feature `svm`, das Modul und `/dev/kvm` (KVM), die
QEMU-Pakete, der `libvirtd`-Dienst und die Clients. Genau das macht der
read-only Preflight-Check — er ändert nichts, sondern sammelt nur Befunde und
gibt am Ende eine Zusammenfassung aus:

```bash
./scripts/00-preflight.sh
```

Was dabei geprüft wird und wie man auftauchende Warnungen abstellt, steht in
[Kapitel 01](01-host-voraussetzungen.md).
