# Wie zuhause: Dotfiles & Toolchain in den Gast

**Warum es zählt:** Eine frische Kali- oder CachyOS-VM fühlt sich an wie ein
fremdes Konto. Kein `fzf`, kein vernünftiges `bat`-Highlighting, eine `bash`, die
auf jeden Tippfehler stumm reagiert, ein `nvim`, das es gar nicht erst gibt. Genau
dieser Reibungsverlust ist der Grund, warum man Experimente abbricht und Aufgaben
auf dem Host erledigt, wo die VM eigentlich der sichere Ort dafür wäre. Das Ziel
dieses Kapitels ist deshalb, dass sich der Gast in zwei Minuten anfühlt wie der
Debian-Host — gleiche Shell-Module, gleiche Aliases, gleiche Tools — und zwar
über zwei Distributionen hinweg (apt bei Kali, pacman bei CachyOS). Eine Sache
übernimmt man dabei bewusst **nicht**: die Identität. SSH-Schlüssel und die
Git-Identität gehören nicht in einen Gast, der wegwerfbar oder offensiv ist. Das
steht so schon in der dotfiles-README und gilt im Gast erst recht.

## Das Dotfiles-Modell, kurz rekapituliert

Bevor die Dotfiles in den Gast kommen, lohnt es sich, das Modell zu kennen, das
sie tragen — sonst kopiert man im Gast versehentlich das alte, schon abgeschaffte
Sync-Modell nach.

- **Eine Wahrheit per Symlink.** `install.sh` im dotfiles-Repo verlinkt jede
  Datei (`.bashrc`, `.profile`, `.tmux.conf`, `.gitconfig`, die Alacritty-Config)
  als Symlink ins Home. Editieren heißt damit Repo editieren, danach nur noch
  committen. Das Kopier-Modell mit separatem Sync-Schritt ist bewusst raus, weil
  Kopien innerhalb von Monaten auseinanderlaufen (siehe das Echo davon im
  debian-admin-runbook, Kapitel „Dotfiles and Configuration Drift").
- **Bestehendes wird gesichert, nicht überschrieben.** Trifft `install.sh` auf
  eine echte Datei (kein Symlink), wandert sie vorher in ein Zeitstempel-Backup
  `~/.dotfiles-backup-<datum>`. Im Gast ist das selten relevant — dort ist ohnehin
  alles frisch —, aber das Verhalten ist dasselbe.
- **Modulare Shell.** `~/.bashrc` lädt am Ende jede Datei aus `~/.bashrc.d/*.sh`
  in Dateinamen-Reihenfolge. Die Module dort (`10-editor.sh`, `20-navigation.sh`,
  `40-tools.sh`, …) sind Symlinks ins Repo. Neues Tooling kommt als nummeriertes
  Modul dazu, nicht als Wildwuchs in der `.bashrc`.
- **Maschinenspezifisches in `99-local.sh`.** Das ist eine echte Datei, kein
  Symlink, und steht nicht im Repo. `install.sh` legt sie pro Maschine an
  (Standort-Sprünge `work`/`dl` usw.). Der Loader zieht sie wegen der `99`
  zuletzt. Plattformgebundene Module gaten sich selbst — `90-wsl.sh` lädt nur,
  wenn `WSL_DISTRO_NAME` gesetzt ist, und bleibt im Gast also einfach inert.

Das Schöne an dem Modell für VMs: `git clone && ./install.sh` reicht. Die Module
sind portabel, die wenigen maschinenspezifischen Teile gaten oder generieren sich
selbst. Genau deshalb ist Provisionierung im Gast so billig.

## Cross-Distro: apt (Kali) vs. pacman (CachyOS)

Die beiden Zielgäste teilen sich dasselbe Dotfiles-Repo, aber nicht denselben
Paketmanager. Kali ist Debian-basiert (apt), CachyOS ist Arch-basiert (pacman).
Die Toolchain ist inhaltlich dieselbe, nur die Paketnamen und vor allem die
**Binärnamen** weichen ab. Das ist der eine Stolperstein, der die Dotfiles sonst
halb funktionieren lässt.

| Tool | Debian/Kali (apt) | Arch/CachyOS (pacman) | Binärname Debian | Binärname Arch |
|---|---|---|---|---|
| git | `git` | `git` | `git` | `git` |
| curl | `curl` | `curl` | `curl` | `curl` |
| fzf | `fzf` | `fzf` | `fzf` | `fzf` |
| fd | `fd-find` | `fd` | **`fdfind`** | `fd` |
| ripgrep | `ripgrep` | `ripgrep` | `rg` | `rg` |
| bat | `bat` | `bat` | **`batcat`** | `bat` |
| tmux | `tmux` | `tmux` | `tmux` | `tmux` |
| jq | `jq` | `jq` | `jq` | `jq` |
| neovim | `neovim` | `neovim` | `nvim` | `nvim` |
| Build-Toolchain | `build-essential` | `base-devel` | — | — |

Die beiden fetten Zeilen sind der Knackpunkt. Auf Debian heißen die Binaries aus
historischen Gründen `fdfind` und `batcat` (Namenskollision mit anderen Paketen),
auf Arch heißen sie schlicht `fd` und `bat`. Die dotfiles sind auf dem Debian-Host
gewachsen und tragen das an zwei Stellen sichtbar:

- `bashrc.d/10-editor.sh` setzt fest `alias bat='batcat'`. Auf Kali stimmt das.
  Auf CachyOS zeigt der Alias ins Leere, weil die Binary dort `bat` heißt — der
  Alias `bat='batcat'` würde das echte `bat` sogar verdecken.
- `bashrc.d/20-navigation.sh` ruft in der `repo()`-Funktion direkt `fd` auf. Auf
  Debian/Kali existiert nur `fdfind`, also läuft `repo()` dort erst, wenn ein
  `fd`-Name vorhanden ist.

Die saubere, drift-freie Lösung ist **nicht**, die Module pro Distro zu forken,
sondern den fehlenden Namen lokal bereitzustellen — genau im Geist des
`99-local.sh`. Auf Kali einen schmalen Shim, der die Debian-Namen auf die im
Repo erwarteten Namen hebt:

```bash
# Auf Kali (Debian-Binaernamen) als ~/.bashrc.d/99-local.sh oder /usr/local/bin-Shim:
# fd -> fdfind, bat bleibt batcat (so erwartet es 10-editor.sh ohnehin).
mkdir -p ~/.local/bin
ln -sfn "$(command -v fdfind)" ~/.local/bin/fd
```

Auf CachyOS heißen `fd` und `bat` korrekt, dort stört nur der `bat='batcat'`-Alias.
Den fängt man am sinnvollsten ebenfalls maschinenlokal ab, statt das versionierte
Modul anzufassen:

```bash
# Auf CachyOS (Arch-Binaernamen) als ~/.bashrc.d/99-local.sh:
# Das im Repo gesetzte alias bat='batcat' wieder loesen, hier heisst die Binary bat.
unalias bat 2>/dev/null || true
```

`provision-guest.sh` installiert pro Distro die richtige Paketliste und weist im
Abschluss explizit auf diese Binärnamen-Differenz hin, damit der Stolperstein nicht
erst beim ersten `repo`- oder `bat`-Aufruf auffällt. Die installierten Listen
sind:

- **Debian/Kali (apt):** `git curl fzf fd-find ripgrep bat tmux jq neovim
  build-essential spice-vdagent qemu-guest-agent`
- **Arch/CachyOS (pacman):** `git curl fzf fd ripgrep bat tmux jq neovim
  base-devel spice-vdagent qemu-guest-agent`

## Repo und Dotfiles in den Gast bekommen

Zwei Dinge müssen in den Gast, bevor irgendetwas „wie zuhause" aussieht:

1. **Dieses Repo (`qemu-lernen`) selbst.** `provision-guest.sh` läuft *im Gast* und
   sourct `scripts/lib/common.sh` neben sich — es reist also nicht als einzelne
   Datei, sondern braucht das ganze `scripts/`-Verzeichnis in der gewohnten
   Struktur. Am einfachsten klont man das komplette Repo in den Gast
   (`git clone https://github.com/drzo1dberg/qemu-lernen.git`) und ruft daraus
   `./scripts/provision-guest.sh` auf.
2. **Die Dotfiles.** Die holt `provision-guest.sh` dann selbst — per `DOTFILES_URL`
   (git-clone) oder aus einem read-only gemounteten Pfad (`--dotfiles-path`).

Für den Transport von beidem gibt es dieselben zwei Wege. Sie enden gleich:
`provision-guest.sh` läuft, danach steht im Gast-Home ein `install.sh`-Symlink-Baum
samt `99-local.sh`.

### Weg A: git clone über HTTPS (der Standard)

Im Gast liegt kein SSH-Key — und soll auch keiner liegen (siehe unten). Deshalb
klont man über **HTTPS**, nicht über die `git@`-URL aus der dotfiles-README. Genau
dafür steht `DOTFILES_URL` in der `config.env` schon auf der HTTPS-Variante:

```
DOTFILES_URL=https://github.com/drzo1dberg/dotfiles.git
```

`provision-guest.sh` nimmt diese URL als Default und klont die Dotfiles in den Gast,
dann läuft `install.sh` darin. Den Clone des `qemu-lernen`-Repos (für das Skript
selbst, Punkt 1 oben) macht man im selben Schritt. Das alles setzt voraus, dass der
Gast ins Netz kommt — bei CachyOS über das NAT-Netz ohnehin gegeben, bei Kali nur im
**kurzen, bewussten NAT-Fenster**, das du ohnehin für das erste `apt full-upgrade`
öffnest (siehe [Kapitel 09](09-kali-vm-sicher.md)): in diesem Fenster klonst du Repo
und Dotfiles, provisionierst, legst den Snapshot `clean` an und gehst zurück ins
isolierte Netz. Für Kali ist das der empfohlene Weg — eine Tür, die du sowieso einmal
öffnest. Im dauerhaft isolierten Zustand fällt git-clone aus, dann nimmt man Weg B.

### Weg B: read-only Mount per virtiofs (kein Netz nötig)

Hängt man den Host-Ordner mit dem geklonten `qemu-lernen`-Repo und den Dotfiles per
virtiofs in den Gast ein, braucht der Gast gar kein Netz. virtiofs braucht shared
memory und das Paket `virtiofsd` auf dem Host, das hier erst noch installiert werden
muss (`sudo apt install virtiofsd`). Im Gast zeigt `provision-guest.sh` dann auf den
Mount-Pfad statt auf eine URL:

```bash
# Im Gast: Dotfiles vom virtiofs-Mount provisionieren, ohne Netz.
./provision-guest.sh --dotfiles-path /mnt/workspace/dotfiles
```

Für **CachyOS** ist das bequem: einen stehenden Share richtet man gleich beim Anlegen
ein (`install-cachyos.sh --share HOSTDIR`, Details in [Kapitel 10](10-cachyos-vm.md)).
Für **Kali** ist ein *stehender* Shared-Folder dagegen tabu — [Kapitel 09](09-kali-vm-sicher.md)
verbietet Host-Brücken zur Kali-VM aus gutem Grund, und `install-kali.sh` hat bewusst
keine `--share`-Option. Wer Kali wirklich netzlos provisionieren will, mountet den
Ordner **einmalig read-only**, provisioniert und entfernt den Share danach wieder —
eine Tür, die man bewusst einmal öffnet und sofort wieder schließt. Im Regelfall ist
für Kali aber Weg A im NAT-Fenster der einfachere und sauberere Weg.

Faustregel: **CachyOS (Daily Driver, NAT)** → Weg A direkt, oder stehender `--share`.
**Kali (isoliert)** → Weg A im bewusst geöffneten NAT-Fenster (empfohlen); Weg B nur
als einmaliger, danach entfernter Read-only-Mount.

## Gast-Agenten: das oft vergessene Stück

Zur „wie zuhause"-Erfahrung gehören die zwei Agenten, ohne die der Komfort spürbar
fehlt:

- **`spice-vdagent`** liefert geteilte Zwischenablage zwischen Host und Gast und
  automatisches Anpassen der Auflösung, wenn man das Fenster zieht. Das ist der
  Grund, warum ein frisch installierter Gast sich „klemmig" anfühlt: ohne den
  Agenten ist die Auflösung starr und Copy-Paste tot.
- **`qemu-guest-agent`** lässt den Host sauber mit dem Gast reden — vor allem für
  geordnetes Herunterfahren statt hartes Ausschalten (relevant in
  [Kapitel 12](12-betrieb-und-wartung.md)).

`provision-guest.sh` installiert beide aus der Distro-Paketliste und aktiviert die
Dienste. Die Unit-Namen unterscheiden sich leicht je nach Distro; das Skript wählt
die richtigen und macht im Kern:

```bash
# Gast-Agenten aktivieren (Unit-Namen je nach Distro, das Skript waehlt korrekt).
sudo systemctl enable --now spice-vdagentd qemu-guest-agent
```

Die Clipboard-Bequemlichkeit ist auf der Kali-Seite zugleich ein Sicherheits-Thema:
gerade dort will man Zwischenablage und Shared-Folder **nicht** gedankenlos
aktivieren. Bei Kali also bewusst sparsam mit dem Agenten umgehen, bei CachyOS als
Daily Driver gern voll. Diese Disziplin steht ausführlich in
[Kapitel 09](09-kali-vm-sicher.md), die grafische Seite davon (SPICE, virtio-gpu)
in [Kapitel 05](05-grafik-und-desktop.md).

## Was bewusst NICHT in den Gast gehört

Die dotfiles-README zieht eine klare Linie, und im Gast wird sie noch wichtiger:

- **SSH-Config und SSH-Keys gehören nicht in den Gast.** Sie enthalten interne
  Host-Einträge und sind das Letzte, was man in einer offensiven Kali-VM oder einer
  rolling CachyOS-VM liegen haben will. Deshalb HTTPS für den Dotfiles-Clone, kein
  `git@`.
- **Die Git-Identität ist maschinenspezifisch.** Die versionierte `.gitconfig`
  trägt bewusst keinen `[user]`-Block; sie includet `~/.gitconfig.local`, die
  `install.sh` pro Maschine anlegt. Fehlt sie, verweigert git Commits mit
  Identitätsfehler — gewollt lautes Scheitern statt falscher Mail. In einem
  Wegwerf-Gast will man oft gar keine Identität setzen; lässt man `~/.gitconfig.local`
  fehlen, kann man im Gast schlicht nicht versehentlich mit der privaten oder der
  Arbeits-Adresse committen. Das ist hier ein Feature.
- **`99-local.sh` ist gast-lokal.** Die Standort-Sprünge des Hosts (`work` nach
  `/storage/workspace01` usw.) ergeben im Gast keinen Sinn. Genau dafür ist die
  Datei nicht im Repo: im Gast bleibt sie leer oder trägt die oben gezeigten
  Binärnamen-Shims.

So bleibt das Dotfiles-Repo eine portable Wahrheit, die der Gast erbt, ohne dass
der Gast etwas Sensibles oder Host-Spezifisches mitschleppt.

## Das Skript dazu

`scripts/provision-guest.sh` erledigt den ganzen Ablauf — es **läuft im Gast**,
nicht auf dem Host. Es erkennt apt vs. pacman selbst, installiert die richtige
Toolchain samt Gast-Agenten, holt die Dotfiles (URL oder virtiofs-Pfad) und ruft
`install.sh` darin auf.

Standardweg über HTTPS (nutzt `DOTFILES_URL` aus der config.env):

```bash
./provision-guest.sh
```

Dotfiles aus einem read-only Mount, ganz ohne Netz (etwa ein einmaliger, danach
wieder entfernter virtiofs-Share):

```bash
./provision-guest.sh --dotfiles-path /mnt/workspace/dotfiles
```

Andere Dotfiles-Quelle explizit angeben oder die CLI-Schicht ohne
Desktop-Komfort provisionieren:

```bash
./provision-guest.sh --dotfiles-url https://github.com/drzo1dberg/dotfiles.git --no-desktop
```

Danach in der Gast-Shell ein `reload` (oder neu anmelden), und der Gast fühlt sich
an wie zuhause: gleiche Aliases, gleiches `fzf`, gleiches `nvim`. Bleibt nur, den
einen distro-spezifischen Binärnamen-Shim (oben) zu prüfen, falls `repo` oder
`bat` sich noch quer stellen.

---

Weiter zu [Kapitel 12: Betrieb & Wartung](12-betrieb-und-wartung.md) — wie die
fertig eingerichteten VMs dauerhaft sicher laufen. Zurück zur
[Übersicht](../README.md).
