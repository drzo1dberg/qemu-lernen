# Netzwerk: user-mode, NAT, isoliert

## Warum es zählt

Netzwerk ist die Stelle, an der eine VM aufhört, ein Sandkasten zu sein, und
anfängt, mit der Welt zu reden — und damit die Welt mit ihr. Die Frage ist nie
nur „kommt der Gast ins Internet", sondern „wer kann wen erreichen": Gast →
Internet, Gast → Host, Gast → dein LAN, LAN → Gast. Jede dieser Richtungen ist
eine eigene Entscheidung mit eigener Angriffsfläche. Für eine harmlose CachyOS-VM
willst du bequemes NAT. Für eine offensive Kali-VM willst du das genaue Gegenteil:
ein Netz, aus dem heraus nichts dein echtes Netzwerk berührt. Wer die drei
Grundmodi versteht — user-mode, NAT-Bridge, isoliert — wählt bewusst statt
versehentlich. In QEMUs Netzwerk steckt eine Menge stiller Standard-Großzügigkeit;
*Understand before you disable* gilt hier in beide Richtungen.

Die drei Modi entstehen auf zwei Ebenen: roh in der `qemu-system-x86_64`-CLI
(user-mode) und in libvirt (NAT und isoliert als persistente Netze). Wir lernen
erst die rohe Variante, weil sie zeigt, *was* passiert, und nutzen dann libvirt
für den Dauerbetrieb.

## Die zwei Hälften jedes QEMU-Netzwerks

Ein QEMU-Netzwerk hat immer zwei getrennte Teile, die man nicht verwechseln darf:

- **Frontend** — das, was der Gast als Hardware sieht. Eine emulierte oder
  paravirtualisierte NIC. Wir nehmen durchgehend `virtio-net`
  (`model=virtio-net-pci`): paravirtualisiert, schnell, ein eigener Gast-Treiber
  statt einer nachgebauten echten Karte (siehe [Kapitel 00](00-mentales-modell.md)
  zu virtio vs emuliert).
- **Backend** — wie QEMU diese NIC auf der Host-Seite anbindet. `user` (slirp),
  ein TAP an einer Bridge (NAT oder isoliert), oder gar nichts.

Roh kombiniert das die `-nic`-Option: links das Backend, dann durch Komma
getrennt das Frontend-Modell. `-nic user,model=virtio-net-pci` heißt also
„user-mode-Backend, virtio-net-Frontend". `-nic none` heißt „dieser VM gar keine
NIC geben". libvirt trennt dasselbe in `<interface>` (Frontend-Modell) und ein
benanntes `<network>` (Backend).

## user-mode (slirp): der eingebaute Nullaufwand-Modus

user-mode ist QEMUs Standard, wenn du nichts anderes sagst. QEMU baut komplett im
Userspace einen kleinen NAT-Router nach (historisch „slirp"): kein Kernel-Recht,
keine Bridge, keine Konfiguration am Host. Der Gast bekommt per eingebautem DHCP
eine Adresse aus `10.0.2.0/24`, sieht `10.0.2.2` als Gateway und `10.0.2.3` als
DNS und kommt darüber ins Internet — so wie der Host ins Internet kommt.

Das ist der Modus aus [Kapitel 02](02-erstes-iso-booten.md): bequem,
unprivilegiert, ideal zum Lernen. Die rohen Flags:

```bash
# user-mode-Netz mit virtio-NIC (Default in run-iso.sh / run-vm.sh)
-nic user,model=virtio-net-pci
```

### Die Grenzen, die man kennen muss

user-mode ist absichtlich asymmetrisch — und genau das ist seine Sicherheitseigenschaft:

- **Raus geht (fast) alles, rein geht nichts.** Der Gast erreicht das Internet,
  aber von außen — und auch vom Host — ist der Gast nicht direkt ansprechbar. Es
  gibt keine route zum Gast. Das ist kein Bug, das ist NAT.
- **Den Host erreichst du über `10.0.2.2`.** Diese Adresse ist im user-Netz der
  Host selbst (das Gateway). Praktisch: ein Webserver auf dem Host ist aus dem
  Gast unter `10.0.2.2` erreichbar.
- **ICMP/ping ist eingeschränkt**, weil slirp im Userspace keine rohen Sockets
  benutzt. „ping geht nicht, aber `curl` schon" ist im user-mode normal — kein
  Grund zur Fehlersuche.
- **Performance ist mäßig**, weil jedes Paket durch den Userspace läuft. Für
  Installation, Updates und Lernen völlig ausreichend; für Durchsatz nicht.

### Port-Forwarding (hostfwd): rein kommen, wenn du es willst

Weil von außen nichts reinkommt, brauchst du für SSH in den Gast einen
ausdrücklich durchgereichten Port. Das ist `hostfwd`: ein Loch, das du selbst
bohrst, in einer Richtung, auf einem Port.

```bash
# SSH des Gasts (Port 22) auf Host-Port 2222 weiterleiten
-nic user,model=virtio-net-pci,hostfwd=tcp::2222-:22
```

Danach:

```bash
ssh -p 2222 michael@localhost
```

Lies `hostfwd=tcp::2222-:22` als „TCP, Host-Seite Port 2222 (leerer Host-Teil =
alle/lokal), zu Gast-Port 22". Mehrere Forwards hängst du als weitere
`hostfwd=...`-Paare an. Wichtig fürs mentale Modell: *nur* die Ports, die du so
durchreichst, sind von außen erreichbar — alles andere am Gast bleibt unsichtbar.
Das ist die saubere Standardhaltung: explizit öffnen statt implizit offen.

user-mode hat aber eine harte Grenze fürs Lernziel: **Gäste im selben user-Netz
können einander nicht sehen** (jede VM kriegt ihr eigenes `10.0.2.0/24`), und du
hast keine persistente, benannte Topologie. Sobald du mehrere VMs, Autostart und
vor allem *kontrollierte Isolation* willst, wechselst du zu libvirt-Netzen.

## libvirt-NAT: der Daily-Driver-Modus (virbr0)

Auf dem Host läuft bereits das libvirt-Netz **`default`** (NAT, aktiv und
autostart — siehe Host-Lage in [Kapitel 01](01-host-voraussetzungen.md)). Es ist
dasselbe Prinzip wie user-mode, aber „echt" und persistent gebaut:

- libvirt legt eine Software-Bridge **`virbr0`** an (typisch `192.168.122.1/24`).
- Ein `dnsmasq` pro Netz macht DHCP und DNS für die Gäste.
- libvirt setzt die nötigen Firewall/NAT-Regeln (Masquerade), damit der Gast über
  den Host ins Internet kommt.
- Jeder Gast hängt per TAP-Gerät an `virbr0`.

Im Unterschied zu user-mode hängen hier **alle Gäste am selben `default`-Netz an
derselben Bridge** — sie sehen einander auf Layer 2, sie haben stabile Adressen,
das Netz übersteht Reboots. Das ist genau das, was eine Daily-Driver-VM will. In
der Config heißt dieses Netz `NET_DEFAULT` (Wert `default`).

Inspizieren (kein `sudo`, du bist in Gruppe `libvirt` —
[Kapitel 07](07-libvirt-virt-install.md)):

```bash
virsh -c qemu:///system net-list --all
virsh -c qemu:///system net-info default
virsh -c qemu:///system net-dumpxml default
```

So wird das `default`-Netz an eine VM gehängt — exakt der Aufruf, den
[`install-cachyos.sh`](../scripts/install-cachyos.sh) für den Daily-Driver
verwendet:

```bash
# in virt-install: NAT-Netz, virtio-NIC (NET_DEFAULT = "default")
--network network=default,model=virtio
```

Sicherheits-Sicht NAT: nach **draußen** ist der Gast frei (Internet, und je nach
Host-Firewall auch dein LAN, da der Host routet). Nach **innen** ist der Gast wie
bei user-mode geschützt — von außen nicht direkt erreichbar, solange du keine
Forwards/Portmappings einrichtest. Für CachyOS genau richtig; für Kali zu viel
Freiheit.

## Isoliertes Netz (forward mode none): die Mauer für Kali

Der dritte Modus ist die bewusste Abschottung. Ein libvirt-Netz mit
`<forward mode='none'/>` bekommt **keine** NAT-Regeln und **keine** Route nach
draußen. Die Gäste an diesem Netz können untereinander reden (gemeinsame Bridge),
aber:

- **kein Internet** — es gibt keinen Forward, kein Masquerade,
- **kein Weg ins LAN** — der Host routet dieses Netz nicht weiter,
- in unserer Variante hat die Bridge **keine IP** und es läuft **kein DHCP/DNS**,
  also gibt es nicht einmal ein Gateway, das man ansprechen könnte. Das ist ein
  echter Käfig, kein „nur halb offen".

Das ist die richtige Grundhaltung für eine offensive Distro: was im Kali-Netz
passiert, bleibt im Kali-Netz. In der Config heißt dieses Netz `NET_ISOLATED`
(Wert `isolated`); angelegt und verwaltet wird es von
[`net-isolated.sh`](../scripts/net-isolated.sh). Das Skript definiert dafür eine
Netz-XML im Kern so:

```xml
<network>
  <name>isolated</name>
  <forward mode='none'/>
  <bridge name='virbr-iso' stp='on' delay='0'/>
</network>
```

Kein `<ip>`-Block, kein `<dhcp>` — die Gäste vergeben sich Adressen selbst (oder
bekommen keine), und nach draußen führt nichts. `forward mode='none'` ist der
entscheidende Unterschied zu `default` (dort `forward mode='nat'`).

So hängt eine Kali-VM an diesem Netz — der Default von
[`install-kali.sh`](../scripts/install-kali.sh):

```bash
# in virt-install: isoliertes Netz, virtio-NIC (NET_ISOLATED = "isolated")
--network network=isolated,model=virtio
```

### Update-Fenster: kurz NAT, dann zurück in den Käfig

Eine vollständig isolierte VM kann sich nicht selbst aktualisieren — sie kommt ja
nicht ins Netz. Der disziplinierte Ablauf: **Snapshot, kurz auf NAT umhängen,
updaten, zurück auf isoliert.** Die Reihenfolge der Skripte (Details in
[Kapitel 09](09-kali-vm-sicher.md)):

```bash
# 1. Sicherheitsnetz, bevor die VM kurz online geht
./scripts/snapshot.sh create kali vor-update

# 2. VM herunterfahren, dann die NIC kurz auf das NAT-Netz umhaengen
virsh -c qemu:///system shutdown kali
virsh -c qemu:///system domiflist kali          # MAC/Quelle der NIC ablesen
# NIC im laufenden+persistenten Zustand auf "default" zeigen lassen:
#   virsh domif-setlink / oder XML-Edit der <interface source network=...>
virsh -c qemu:///system edit kali               # <source network='default'/>
virsh -c qemu:///system start kali

# 3. Im Gast updaten (sudo apt update && sudo apt full-upgrade), dann:
virsh -c qemu:///system shutdown kali
virsh -c qemu:///system edit kali               # zurueck auf 'isolated'
virsh -c qemu:///system start kali
```

Merke: das Update-Fenster ist die *einzige* Zeit, in der Kali online ist, und es
ist so kurz wie möglich. Reversible beats permanent — der Snapshot vorher macht
selbst ein verseuchtes Update folgenlos.

Wenn das isolierte Netz noch nicht existiert, melden die Skripte das und
verweisen auf das Anlegen (siehe „Das Skript dazu").

## Bridged: ins LAN — kurz erwähnt, bewusst nicht der Weg hier

Es gibt einen vierten Modus: **Bridged Networking**. Dabei hängt der Gast über
eine Host-Bridge direkt am physischen LAN und bekommt eine Adresse von deinem
echten Router — die VM ist dann ein vollwertiger Rechner *neben* dem Host im
Netzwerk, von jedem Gerät im LAN erreichbar.

Das ist mächtig (echte LAN-Dienste in der VM), aber für dieses Lernrepo bewusst
nicht der Weg:

- **Komplex** auf einem Wayland/GNOME-Desktop-Host: man braucht eine echte
  Host-Bridge über NetworkManager/`bridge-utils`, was die Host-Netzwerkkonfiguration
  anfasst — genau die Art „permanenter" Eingriff, die das Runbook meidet.
- **Exponiert ins LAN**: die VM ist sofort für das ganze Heimnetz sichtbar. Für
  eine offensive Kali-VM ist das das Schlimmstmögliche; für eine Lern-VM unnötig.

Für alles in diesem Repo reichen user-mode (Lernen, [Kapitel 02](02-erstes-iso-booten.md)),
NAT (Daily-Driver CachyOS, [Kapitel 10](10-cachyos-vm.md)) und isoliert (Kali,
[Kapitel 09](09-kali-vm-sicher.md)). Bridged nur, wenn du später eine VM wirklich
als LAN-Server betreiben willst — dann separat und mit Bedacht.

## Welcher Modus wann

| Modus | Erreichbarkeit | Wofür hier | Wie |
|---|---|---|---|
| user-mode (slirp) | raus ja, rein nur per `hostfwd` | Lernen, einzelne Live-ISOs | `-nic user,model=virtio-net-pci` (roh) |
| NAT (`default`) | raus ja, rein nein (ohne Mapping) | CachyOS Daily-Driver | `--network network=default,model=virtio` |
| isoliert (`isolated`) | nichts raus, nichts rein | Kali (Default), gefährliche Übungen | `--network network=isolated,model=virtio` |
| bridged | volle LAN-Präsenz | hier nicht — nur erwähnt | eigene Host-Bridge nötig |

## Das Skript dazu

Das isolierte Netz baust und verwaltest du mit
[`scripts/net-isolated.sh`](../scripts/net-isolated.sh). Es definiert das Netz aus
einer temporären XML (`forward mode='none'`), startet es und setzt Autostart —
ohne `sudo`, gegen `qemu:///system`.

```bash
# Isoliertes Netz anlegen (Default-Name aus NET_ISOLATED = "isolated")
./scripts/net-isolated.sh create

# Status ansehen (zeigt net-info)
./scripts/net-isolated.sh status

# Starten / stoppen
./scripts/net-isolated.sh start
./scripts/net-isolated.sh stop

# Wieder entfernen (net-destroy + net-undefine, hinter Rueckfrage)
./scripts/net-isolated.sh destroy
```

Lege das isolierte Netz **vor** der Kali-Installation an — `install-kali.sh`
erwartet es als Default-Netz. Den vollständigen, sicheren Kali-Ablauf
(net-isolated → ISO laden → installieren → Snapshot → arbeiten → revert) führt
[Kapitel 09](09-kali-vm-sicher.md) durch; die rohen Display- und Netz-Defaults der
Lern-Runner stehen in [Kapitel 02](02-erstes-iso-booten.md) und
[Kapitel 05](05-grafik-und-desktop.md). Wie aus diesen Netzen libvirt-`<network>`-Einträge
werden, vertieft [Kapitel 07](07-libvirt-virt-install.md).
