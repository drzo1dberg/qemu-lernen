# Grafik & Desktop: SPICE, virtio-gpu, Clipboard

## Warum es zählt

Eine VM ohne brauchbare Grafik bleibt ein Terminal in einem Fenster. Sobald du
einen echten Desktop fahren willst — Kali mit GUI, CachyOS als Daily-Driver —
entscheidet die Grafik-Schicht darüber, ob sich das Gast-System wie ein Rechner
anfühlt oder wie eine ruckelnde Demo. Drei Dinge zählen praktisch: ein
Display-Protokoll, das Maus, Tastatur und Bildschirm sauber überträgt; ein
virtio-Grafikgerät, das 3D-Beschleunigung an die Host-GPU durchreicht; und ein
Gast-Agent, der Clipboard, Auflösung und sauberes Herunterfahren regelt. Dieses
Kapitel klärt das *Warum* hinter jeder dieser Wahlen, damit du nicht blind Flags
kopierst, die später Grafik kosten oder Sicherheit aufweichen.

Der Host hat genau **eine** GPU (NVIDIA RTX 2070 SUPER), und der Desktop läuft auf
GNOME/Wayland. Diese zwei Fakten bestimmen den ganzen Weg: GPU-Passthrough fällt
aus, also liefern wir 3D über **virgl** statt über durchgereichte Hardware. Das
ist keine Notlösung, sondern die richtige Architektur für einen Single-GPU-Laptop,
der parallel seinen eigenen Desktop fahren muss.

## SPICE oder VNC?

Beide sind Remote-Display-Protokolle für VMs — du redest also nicht direkt mit der
QEMU-Fensterausgabe, sondern mit einem Protokoll-Server, an den sich ein Client
hängt. Der Unterschied liegt im Funktionsumfang:

| | VNC | SPICE |
|---|---|---|
| Bildübertragung | einfach, robust, überall | optimiert, mehrere Displays |
| Clipboard Host↔Gast | nein (von Haus aus) | ja, über `spice-vdagent` |
| Auto-Resize bei Fenstergröße | nein | ja, über `spice-vdagent` |
| 3D / OpenGL (virgl) | nein | ja, mit `gl=on` |
| Audio, USB-Redirect | nein | ja |
| Client | beliebiger VNC-Viewer | `remote-viewer`/`virt-viewer`/`spicy` |

Faustregel: **VNC nur, wenn du headless über eine simple Bridge willst und sonst
nichts** (etwa ein Server ohne Desktop). Für alles mit grafischer Oberfläche —
also genau unsere zwei Ziel-VMs — ist **SPICE** die richtige Wahl, weil Clipboard,
Auto-Resize und 3D ohne Bastelei funktionieren. Im weiteren Verlauf nehmen wir
durchweg SPICE; VNC erwähnen wir nur, damit du den Unterschied einordnen kannst.

Ein dritter Modus existiert noch und ist beim Lernen am bequemsten: **GTK**. Dabei
zeichnet QEMU direkt ein lokales Fenster, ohne ein Protokoll dazwischen. Das ist
ideal, um schnell ein ISO zu booten, hat aber keinen Gast-Agenten-Pfad für
Clipboard und kein Remote-Display. Für die rohe CLI nehmen wir GTK, für den
Dauerbetrieb SPICE.

## Das Grafikgerät: virtio-vga-gl + virgl

Die Display-Wahl ist die eine Hälfte, das emulierte Grafikgerät im Gast die
andere. QEMU bietet mehrere: `std` (langsam, kompatibel), `qxl` (klassisch für
SPICE, kein modernes 3D) und **`virtio-vga-gl`** — ein paravirtualisiertes
Grafikgerät (siehe [Kapitel 00](00-mentales-modell.md) zu virtio: der Gast weiß,
dass er virtualisiert ist, und spart sich die Emulation echter Hardware).

Mit `virtio-vga-gl` plus eingeschaltetem OpenGL (`gl=on`) übersetzt **virgl** die
3D-Aufrufe des Gastes (OpenGL) und führt sie auf der Host-GPU aus. So bekommt der
Gast echte 3D-Beschleunigung, ohne dass die GPU exklusiv an ihn durchgereicht
werden muss. Genau das brauchen wir bei nur einer GPU.

Roh sieht die Kombination so aus — einmal als lokales GTK-Fenster, einmal über
SPICE:

```bash
# GTK: QEMU oeffnet ein lokales Fenster, 3D ueber virgl auf der Host-GPU
qemu-system-x86_64 ... -display gtk,gl=on -device virtio-vga-gl

# SPICE: spice-app startet lokal remote-viewer, mit Clipboard/USB/Audio
qemu-system-x86_64 ... -display spice-app,gl=on -device virtio-vga-gl
```

`spice-app` ist die bequeme Variante: QEMU richtet den SPICE-Server ein **und**
startet automatisch einen lokalen `remote-viewer`, der sich verbindet. Du musst
keinen Client von Hand starten und keinen Port verwalten. Das `gl=on` an beiden
Stellen ist der Schalter, der virgl überhaupt aktiviert — fehlt es, läuft die
Grafik in Software und 3D ist tot.

Wayland-Host: Das funktioniert. GTK und SPICE laufen unter GNOME/Wayland sauber;
du brauchst keinen X11-Fallback. Falls ein älterer Client zickt, hilft im
Einzelfall `GDK_BACKEND=x11` vor dem Aufruf, aber im Normalfall ist das nicht
nötig.

## GPU-Passthrough: hier bewusst nicht

Echtes GPU-Passthrough (vfio-pci) reicht eine physische GPU vollständig an den Gast
durch — maximale 3D-Leistung, aber die GPU ist dann für den Host weg. Bei **einer**
GPU würde das den Host-Desktop abklemmen, und ohne zweite Karte für die Konsole
ist das nicht praktikabel. Passthrough ist eine Option, **wenn eine zweite GPU
vorhanden ist**; auf diesem Host setzen wir bewusst auf virgl. Mehr dazu führen
wir hier nicht aus.

## Gast-Agenten: was Clipboard & Co. erst möglich macht

Das Grafikgerät überträgt nur das Bild. Die komfortablen Funktionen kommen erst,
wenn **im Gast** zwei kleine Dienste laufen:

- **`spice-vdagent`** — der SPICE-Gast-Agent. Er regelt das gemeinsame
  **Clipboard** zwischen Host und Gast, das **Auto-Resize** der Gast-Auflösung an
  die Fenstergröße und einen flüssigeren Mauszeiger. Ohne ihn klebt der Gast auf
  einer festen Auflösung und Copy-Paste über die VM-Grenze funktioniert nicht.
- **`qemu-guest-agent`** — der allgemeine QEMU-Gast-Agent. Er reicht Befehle vom
  Host in den Gast (sauberes Herunterfahren über `virsh shutdown`,
  Dateisystem-Freeze für konsistente Snapshots, IP-Abfrage). Er hat nichts mit
  Grafik zu tun, gehört aber in jeden ernsthaften Gast und wird gemeinsam mit dem
  vdagent installiert.

Beide Agenten installiert und aktiviert dir das Provisionierungs-Skript (Paketnamen
`spice-vdagent` und `qemu-guest-agent`, auf Debian/Kali wie auf Arch/CachyOS);
Details und die Cross-Distro-Logik stehen in
[Kapitel 11](11-wie-zuhause-provisioning.md). Auf der Host-Seite ist für das
Clipboard nichts weiter zu tun, solange du SPICE mit dem mitgestarteten
`remote-viewer` nutzt.

Sicherheits-Hinweis, der später bei Kali wichtig wird: Ein gemeinsames Clipboard
ist ein Kanal über die VM-Grenze hinweg. Für einen Daily-Driver ist das bequem;
bei einer offensiven Distro will man genau überlegen, ob man versehentlich etwas
aus dem Gast in den Host kopiert. Die Disziplin dazu steht in
[Kapitel 09](09-kali-vm-sicher.md).

## SPICE-Clients

Wenn du `spice-app` nutzt, startet der Client automatisch. Manchmal willst du den
Client aber selbst aufrufen — etwa um dich an eine über libvirt definierte VM zu
hängen ([Kapitel 07](07-libvirt-virt-install.md)). Drei Programme sind aus dem
Paket `spice-client-gtk` installiert:

- **`virt-viewer`** — verbindet sich anhand des libvirt-Namens direkt mit der VM,
  z.B. `virt-viewer --connect qemu:///system kali`. Die übliche Wahl für
  libvirt-VMs.
- **`remote-viewer`** — der allgemeinere SPICE/VNC-Client, der eine URI öffnet
  (`spice://…`); das ist auch der Client, den `spice-app` automatisch startet.
- **`spicy`** — ein schlanker SPICE-Client zum direkten Verbinden auf Host/Port,
  nützlich zum Testen.

## Das Skript dazu

Die rohe Display-Wahl steckt im Lern-Runner für installierte VMs: `run-vm.sh`
nimmt `--display gtk` oder `--display spice` und setzt im Hintergrund genau die
oben gezeigten `virtio-vga-gl`- und `gl=on`-Flags. So bootest du eine fertige Disk
mit 3D über SPICE:

```bash
./scripts/run-vm.sh /storage/vms/cachyos.qcow2 --display spice
```

Und als lokales GTK-Fenster, etwa zum schnellen Nachschauen:

```bash
./scripts/run-vm.sh /storage/vms/cachyos.qcow2 --display gtk
```

Die Gast-Seite — `spice-vdagent` und `qemu-guest-agent` installieren und
aktivieren, damit Clipboard und Auto-Resize greifen — übernimmt das
Provisionierungs-Skript, das **im Gast** läuft:

```bash
./provision-guest.sh --dotfiles-url https://github.com/drzo1dberg/dotfiles.git
```

Wie man dasselbe dauerhaft über libvirt einrichtet (`--graphics spice,gl.enable=yes`,
`--video virtio`), steht in [Kapitel 07](07-libvirt-virt-install.md); zur
Provisionierung im Gast siehe [Kapitel 11](11-wie-zuhause-provisioning.md).
