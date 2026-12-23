# Automated Dangerzone Document Sanitization & Syncthing Pipeline

Ein hochsicherer, vollautomatisierter Workflow zur steganografischen und makrobasierten Bereinigung potenziell gefährlicher Dokumente (PDF, DOCX, XLSX, Images) auf dem Debian 13 Homelab-Server (`lab`). Die Pipeline kombiniert **Syncthing** für die verschlüsselte Datei-Synchronisation, **systemd Path- & Service-Units** für die Event-Steuerung, ein benutzerdefiniertes **Podman/gVisor-Sandbox-Environment** und ein automatisiertes **Uptime Kuma Push-Heartbeat-Monitoring**.

---

## 📋 Inhaltsverzeichnis
- [1. Architektur & Datenfluss](#1-architektur--datenfluss)
- [2. Systemd Path- & Service-Automation](#2-systemd-path---service-automation)
- [3. Script-Komponenten & Podman-Wrapper](#3-script-komponenten--podman-wrapper)
- [4. Syncthing-Integration & `.stignore`-Filterregeln](#4-syncthing-integration--stignore-filterregeln)
- [5. Troubleshooting & Incident-Logs](#5-troubleshooting--incident-logs)
- [6. System-Audit & Verifikations-Befehle](#6-system-audit--verifikations-befehle)

---

## 1. Architektur & Datenfluss

Der Sanitization-Prozess konvertiert eingehende Dokumente in Pixel-Arrays innerhalb isolierter Einweg-Container und baut daraus saubere, strukturierte PDFs ohne aktive Makros, Embedded Scripts oder versteckte Metadaten neu auf.

```text
 Client (Laptop / Smartphone)
       │
       ▼ (Syncthing Encrypted Sync)
 ┌────────────────────────────────────────────────────────────────────────┐
 │ Debian Server ("lab")                                                  │
 │                                                                        │
 │  1. [/srv/dangerzone/inbox] ◄── Eingehende Dokumente                   │
 │           │                                                            │
 │           ▼ (systemd Path Unit Event Trigger)                          │
 │  2. dangerzone-watch-process.sh ──► Lock-Check & Validation            │
 │           │                                                            │
 │           ▼ (Podman Rootless + gVisor "runsc" Sandbox)                 │
 │  3. dangerzone-cli ──► Isolated Disposable Container (Pixels Conversion)│
 │           │                                                            │
 │           ├───────────────────────────────┐                            │
 │           ▼ (Erfolg)                      ▼ (Fehler / Korrupt)         │
 │  4. [/srv/dangerzone/outbox]     [/srv/dangerzone/failed]              │
 │     (*-safe.pdf)                    (Quarantäne)                       │
 │      + [/srv/dangerzone/processed]                                     │
 │        (Original-Archiv)                                               │
 │           │                                                            │
 │           ▼ (HTTP POST Push)                                           │
 │  5. Uptime Kuma Heartbeat Monitor (Status OK / Error)                  │
 └────────────────────────────────────────────────────────────────────────┘
```

### Komponenten-Matrix

| Komponente | Pfad / Dienst | Funktion |
| :--- | :--- | :--- |
| **Inbox** | `/srv/dangerzone/inbox` | Datei-Eingangsordner (Syncthing `Send & Receive`) |
| **Outbox** | `/srv/dangerzone/outbox` | Ausgabe bereinigter Dateien (`*-safe.pdf`, Syncthing `Send Only`) |
| **Processed** | `/srv/dangerzone/processed` | Lokales Archiv der verarbeiteten Originaldokumente |
| **Failed** | `/srv/dangerzone/failed` | Lokaler Quarantäne-Ordner für fehlgeschlagene Konvertierungen |
| **Systemd Path** | `dangerzone-inbox.path` | Kernel-inotify Überwachung von `/srv/dangerzone/inbox` |
| **Systemd Service**| `dangerzone-inbox.service` | Trigger für die Ausführung des Processor-Skripts |
| **Processor Script**| `/usr/local/bin/dangerzone-watch-process.sh` | Bash-Skript für Lock-Management, CLI-Aufruf & Kuma-Push |
| **Podman Wrapper** | `/usr/local/bin/podman-dangerzone` | OCI-Runtime Patch zur Korrektur von cgroup/gVisor Flags |

---

## 2. Systemd Path- & Service-Automation

Die Automation basiert auf zwei systemd-Einheiten, die unter dem dedizierten unprivilegierten Benutzer `studis` ausgeführt werden (via `systemd` Linger-Feature auch ohne aktive SSH-Sitzung).

### 1. Systemd Path Unit (`/etc/systemd/system/dangerzone-inbox.path`)
Reagiert sofort auf Dateiänderungen im Inbox-Verzeichnis:

```ini
[Unit]
Description=Watch Dangerzone inbox for new documents
Documentation=https://github.com/freedomofpress/dangerzone

[Path]
PathChanged=/srv/dangerzone/inbox
Unit=dangerzone-inbox.service

[Install]
WantedBy=multi-user.target
```

### 2. Systemd Service Unit (`/etc/systemd/system/dangerzone-inbox.service`)
Ein `oneshot`-Dienst, der die Ausführung des Sanitization-Skripts kapselt:

```ini
[Unit]
Description=Sanitize Dangerzone inbox documents via rootless Podman
After=network.target

[Service]
Type=oneshot
User=studis
Group=studis
Environment=HOME=/home/studis
Environment=XDG_RUNTIME_DIR=/run/user/1000
ExecStart=/usr/local/bin/dangerzone-watch-process.sh

[Install]
WantedBy=multi-user.target
```

### 3. Systemd Drop-In Override (`/etc/systemd/system/dangerzone-inbox.service.d/override.conf`)
Zur sicheren Aufbewahrung von Monitoring-Tokens ohne Secrets im Git-Repository:

```ini
[Service]
Environment=KUMA_PUSH_URL=http://<SERVER_IP>:3001/api/push/<KUMA_PUSH_TOKEN>
```
*Berechtigung:* Strict `chmod 600` (nur für `root` lesbar).

---

## 3. Script-Komponenten & Podman-Wrapper

### 1. The Watcher Processor Script (`/usr/local/bin/dangerzone-watch-process.sh`)

Das Skript verwendet `flock`, um parallele Mehrfachstarts bei großen Dateiübertragungen zu verhindern, prüft mit `fuser`, ob Syncthing den Schreibvorgang abgeschlossen hat, und schickt einen HTTP-Push an Uptime Kuma:

```bash
#!/usr/bin/env bash
set -euo pipefail

INBOX="/srv/dangerzone/inbox"
OUTBOX="/srv/dangerzone/outbox"
PROCESSED="/srv/dangerzone/processed"
FAILED="/srv/dangerzone/failed"
LOCK="/run/user/1000/dangerzone-watch.lock"

# Mutex via flock
exec 9>"$LOCK"
flock -n 9 || exit 0

shopt -s nullglob
for src in "$INBOX"/*; do
  [ -f "$src" ] || continue
  base="$(basename "$src")"
  
  # Ignoriere temporäre Syncthing- und System-Dateien
  case "$base" in
    .syncthing.*|*.tmp|~*|.stignore) continue ;;
  esac

  # Prüfe, ob die Datei noch von Syncthing geschrieben wird
  if fuser "$src" >/dev/null 2>&1; then
    echo "File $base is still being written, skipping..."
    continue
  fi

  stem="${base%.*}"
  dst="$OUTBOX/${stem}-safe.pdf"

  echo "Starting sanitization for: $base"
  
  if dangerzone-cli --output-filename "$dst" "$src"; then
    echo "Successfully sanitized: $base -> ${stem}-safe.pdf"
    mv -f "$src" "$PROCESSED/$base"
    
    # Uptime Kuma Push Notification bei Erfolg
    if [ -n "${KUMA_PUSH_URL:-}" ]; then
      curl -fsS --max-time 5 "${KUMA_PUSH_URL}?status=up&msg=Sanitized_${base}" || true
    fi
  else
    echo "ERROR: Sanitization failed for: $base"
    mv -f "$src" "$FAILED/$base"
    
    # Uptime Kuma Push Notification bei Fehler
    if [ -n "${KUMA_PUSH_URL:-}" ]; then
      curl -fsS --max-time 5 "${KUMA_PUSH_URL}?status=down&msg=Failed_${base}" || true
    fi
  fi
done
```

### 2. Podman gVisor Wrapper Script (`/usr/local/bin/podman-dangerzone`)

Aufgrund einer Inkompatibilität zwischen **Podman 5.4.2** und der gVisor-OCI-Runtime (`runsc`) bzgl. der Flag `--cgroups=disabled` filtert dieser Wrapper fehlerhafte Argumente heraus und injiziert die cgroupfs-Verwaltung:

```bash
#!/usr/bin/env bash
set -euo pipefail

pre_args=()
post_args=()
seen_run=0

for arg in "$@"; do
  # Entferne die von Podman 5.4.2/runsc abgelehnte Flag
  if [ "$arg" = "--cgroups=disabled" ]; then
    continue
  fi
  
  if [ "$seen_run" -eq 0 ]; then
    if [ "$arg" = "run" ]; then
      seen_run=1
      post_args+=("$arg" "--runtime=/usr/local/bin/runsc-ignore-cgroups")
    else
      pre_args+=("$arg")
    fi
  else
    post_args+=("$arg")
  fi
done

exec /usr/bin/podman --cgroup-manager=cgroupfs "${pre_args[@]}" "${post_args[@]}"
```

Dangerzone wird so konfiguriert, dass es diesen Wrapper als Container-Engine nutzt:
```bash
dangerzone-cli --set-container-runtime /usr/local/bin/podman-dangerzone
```

---

## 4. Syncthing-Integration & `.stignore`-Filterregeln

Um Endlosschleifen (Re-Triggering durch bereinigte Dateien oder temporäre Chunks) zu verhindern, sind strikte Filterregeln erforderlich.

### 1. Filter für Inbox (`/srv/dangerzone/inbox/.stignore`)
Erlaubt den Upload von Quelldokumenten, ignoriert aber temporäre Syncthing-Dateien und Ausgabedateien:

```text
.syncthing.*
*.tmp
*-safe.pdf
```

### 2. Filter für Outbox (`/srv/dangerzone/outbox/.stignore`)
Sendet nur fertige bereinigte PDFs an Clients zurück:

```text
.syncthing.*
*.tmp
```

### Syncthing Ordner-Typen & Berechtigungen

* **`/srv/dangerzone/inbox`**: Auf Server und Clients als **Send & Receive** eingerichtet.
* **`/srv/dangerzone/outbox`**: Auf dem Server als **Send Only**, auf Clients als **Receive Only** definiert.
* **Archiv & Quarantäne**: Die Ordner `processed/` und `failed/` verbleiben **lokal auf dem Server** und werden nicht via Syncthing geteilt.

---

## 5. Troubleshooting & Incident-Logs

### Incident 1: Podman 5.4.2 & Dangerzone `--cgroups=disabled` Mismatch (Code 125)
* **Symptom:** `dangerzone-cli` bricht mit `Unknown error code '125'` ab. In den Debug-Logs erscheint: `flag provided but not defined: --cgroups=disabled`.
* **Ursache:** Dangerzone v0.11.2 übergibt standardmäßig `--cgroups=disabled` an Podman. Podman 5.4.2 lehnt diese Flag in Kombination mit alternativen OCI-Runtimes wie gVisor (`runsc`) ab.
* **Lösung:** Erstellung des Wrappers `/usr/local/bin/podman-dangerzone`, der `--cgroups=disabled` dynamisch aus der Befehlszeile filtert.

### Incident 2: gVisor `cgroup.subtree_control: permission denied` Error
* **Symptom:** Unprivilegierter Benutzer `studis` kann gVisor-Sandboxen wegen fehlender rootless cgroup-v2-Delegierung nicht starten.
* **Ursache:** Systemd delegiert unter cgroup v2 nicht alle Subsysteme an Nicht-Root-User-Slices.
* **Lösung:** Erstellung von `/usr/local/bin/runsc-ignore-cgroups` und Injektion der Flag `--cgroup-manager=cgroupfs` im Podman-Wrapper.

### Incident 3: Uptime Kuma Push DNS Failure (`Could not resolve host: kuma.lan`)
* **Symptom:** `dangerzone-inbox.service` meldet Curl-Fehler Code 6 beim Versuch, den Status-Push zu senden.
* **Ursache:** Der Hostname `kuma.lan` existiert im lokalen DNS des Servers nicht.
* **Lösung:** Bindung der `KUMA_PUSH_URL` an die direkte Server-IP bzw. Tailscale-IP (`http://100.113.162.36:3001/api/push/<TOKEN>`) via Systemd Drop-In `override.conf`.

### Incident 4: Syncthing `.stignore` Ownership Block (`root:root`)
* **Symptom:** Syncthing meldet Berechtigungsfehler beim Lesen der Ignore-Dateien.
* **Ursache:** `.stignore`-Dateien wurden initial mittels `sudo tee` unter `root:root` angelegt.
* **Lösung:** Berechtigungskorrektur auf den Dienst-User:
  ```bash
  sudo chown studis:studis /srv/dangerzone/inbox/.stignore /srv/dangerzone/outbox/.stignore
  ```

---

## 6. System-Audit & Verifikations-Befehle

### 1. Status der Systemd-Einheiten prüfen
```bash
systemctl is-active dangerzone-inbox.path
systemctl status dangerzone-inbox.service
```

### 2. Live-Konvertierungstest durchführen
```bash
# Testdokument in Inbox ablegen
cp /srv/dangerzone/processed/watch-test.pdf /srv/dangerzone/inbox/test-run.pdf

# Warte 5 Sekunden und überprüfe die Ordner
sleep 5
ls -la /srv/dangerzone/inbox /srv/dangerzone/outbox /srv/dangerzone/processed /srv/dangerzone/failed
```
*Erwartetes Ergebnis:* 
* `test-run.pdf` ist aus `inbox/` verschwunden.
* `test-run-safe.pdf` liegt in `outbox/`.
* `test-run.pdf` liegt archiviert in `processed/`.
* `failed/` ist leer.

### 3. Journal-Logs auslesen
```bash
sudo journalctl -u dangerzone-inbox.service -n 30 --no-pager
```

### 4. Verification des Podman-Wrappers
```bash
/usr/local/bin/podman-dangerzone --version
```
*Erwartete Ausgabe:* `podman version 5.4.2`.
