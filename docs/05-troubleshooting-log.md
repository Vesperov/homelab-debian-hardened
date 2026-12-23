# System-Troubleshooting & Incident Analysis Log

Ein strukturierter technischer Incident-Logbuch-Report zur Dokumentation von Systemfehlern, Diagnosepfaden, Ursachenanalysen (Root Cause Analyses) und nachhaltigen Behebungsmaßnahmen während des Aufbaus des gehärteten Debian 13 Home-Servers (**lab**). 

Dieser Bericht dient als Nachweis praxiserprobter Systemadministrations- und Debugging-Kompetenz im Rahmen der Bewerbung als **Fachinformatiker für Systemintegration (FISI)**.

---

## 📋 Inhaltsverzeichnis
- [1. Methodischer Troubleshooting-Ansatz](#1-methodischer-troubleshooting-ansatz)
- [2. Vorfall 1: USB-lose OS-Installation via Grub2Win (ISO-Scan & RAM Boot)](#2-vorfall-1-usb-lose-os-installation-via-grub2win-iso-scan--ram-boot)
- [3. Vorfall 2: Podman Exit Code 125 & gVisor `runsc` NoCgroups Mismatch](#3-vorfall-2-podman-exit-code-125--gvisor-runsc-nocgroups-mismatch)
- [4. Vorfall 3: Uptime Kuma `ECONNREFUSED` nach Localhost-Rebinding](#4-vorfall-3-uptime-kuma-econnrefused-nach-localhost-rebinding)
- [5. Vorfall 4: Docker Default Bridge Container-DNS Inkompatibilität](#5-vorfall-4-docker-default-bridge-container-dns-inkompatibilität)
- [6. Vorfall 5: Portainer `docker.sock` Volume-Mount & Token Timeout](#6-vorfall-5-portainer-dockersock-volume-mount--token-timeout)
- [7. Vorfall 6: Syncthing Sync-Schleife & Rechte-Blockade auf `.stignore`](#7-vorfall-6-syncthing-sync-schleife--rechte-blockade-auf-stignore)
- [8. Systemische Lerneffekte & FISI-Kernkompetenzen](#8-systemische-lerneffekte--fisi-kernkompetenzen)

---

## 1. Methodischer Troubleshooting-Ansatz

Jede Störung im Homelab-System wird nach dem standardisierten **OSI- & System-Layer-Diagnoseschema** analysiert:

```text
[Symptom-Erfassung] ──► [Isolation (Kernel / Socket / Network / Container)]
                                │
                                ▼
[Verifikation via CLI] ◄── [Ursachenanalyse (Root Cause)] ──► [Nachhaltige Fix-Implementierung]
```

1. **Symptom-Erfassung:** Exakte Isolierung von Fehlermeldungen (Systemd-Logs, Kernel Traces, HTTP-Statuscodes, Exit-Codes).
2. **Schichten-Isolation:** Trennung von Kernel-/Hardware-Ebene, Container-Laufzeitumgebung (Docker/Podman), TCP/IP-Netzwerk-Routing und Applikations-Logik.
3. **Ursachenanalyse (Root Cause Analysis):** Identifikation der tiefgreifenden Konfigurations- oder Architektur-Konflikte.
4. **Remediierung & Reproduktion:** Implementierung deklarativer Skripte, Wrapper oder Systemd-Overlays und abschließende Verifikation.

---

## 2. Vorfall 1: USB-lose OS-Installation via Grub2Win (ISO-Scan & RAM Boot)

### Symptom & Kontext
Beim Versuch, das bestehende Windows-Betriebssystem ohne USB-Installationstick durch ein minimales **Debian 13 (Trixie)** Netinst-System zu ersetzen, schlug der Kernel-Bootvorgang aus dem Grub2Win-Bootloader fehl. Der Installer bricht mit einem Kernel-Panic oder der Fehlermeldung `iso-scan/filename: image not found` ab.

### Ursachenanalyse (Root Cause)
1. **NTFS-Partition Lock:** Windows Fast Startup (`powercfg /h on`) hinterließ das NTFS-Dateisystem in einem unvollständig geschlossenen "Hibernation"-Zustand. Der Linux-Kernel konnte die ISO-Datei auf der NTFS-Partition nicht lesend einhängen.
2. **Loopback-Pfad-Mismatch:** Grub2Win verwendet spezifische GRUB2-Syntax. Wenn die ISO-Datei auf dem Laufwerk verschoben wird oder der Loopback-Befehl nicht explizit auf das Root-Dateisystem verweist, verliert der Kernel nach der Übergabe vom Bootloader den Zugriff auf das virtuelle ISO-Medium.

### Lösung & Implementierung
1. **Deaktivierung von Fast Startup unter Windows:**
   ```cmd
   powercfg /h off
   ```
2. **Exakte GRUB2 Custom-Code Konfiguration in `usersection.cfg`:**
   Durch die Verwendung des Kernel-Parameters `toram` wird das gesamte Netinst-Image beim Booten direkt in den Arbeitsspeicher (RAM) geladen. Dadurch wird die Festplatte vollständig entkoppelt und kann im Installer überschrieben werden:
   ```grub
   menuentry "Debian 13 Netinst Installer (RAM)" {
       savedefault
       set root='(hd0,gpt2)'
       set iso_path="/grub2/iso/debian-netinst.iso"
       loopback loop %iso_path%
       linux (loop)/install.amd/vmlinuz toram iso-scan/filename=%iso_path% priority=low
       initrd (loop)/install.amd/initrd.gz
   }
   ```
3. **Verifikation:** Der Debian-Textinstaller lud vollständig in den RAM, entkoppelte die Festplatte `/dev/sda` und ermöglichte das saubere Partitionieren und Formatieren des gesamten Datenträgers.

---

## 3. Vorfall 2: Podman Exit Code 125 & gVisor `runsc` NoCgroups Mismatch

### Symptom & Kontext
Die automatisierte Dokumenten-Sanitization via Dangerzone brach bei Aufruf von `dangerzone-cli` mit dem Fehler `Unknown error code '125'` ab. In den CLI-Logs wurde die Ausführung von `podman run` gestoppt.

### Ursachenanalyse (Root Cause)
1. **Podman 5.4.2 & `--cgroups=disabled` Konflikt:** Dangerzone übergibt standardmäßig das Flag `--cgroups=disabled` an Podman. Die Standard-OCI-Runtime `runc` verweigert die Ausführung mit diesem Flag unter Podman 5.4.2 und beendet den Prozess sofort mit Exit Code `125`.
2. **Fehlende gVisor (`runsc`) Runtime:** Dangerzone setzt für die isolierte MicroVM-Konvertierung auf gVisor (`runsc`). Da `runsc` im Debian-Standard-Repository fehlte, fiel Podman auf `runc` zurück.
3. **Rootless SubUID/SubGID Mappings:** Dem unprivilegierten Benutzer `studis` fehlten valide Sub-UID/Sub-GID-Einträge in `/etc/subuid` und `/etc/subgid`, was `userns nomap` blockierte.

### Lösung & Implementierung
1. **Installation des offiziellen gVisor Packages:**
   ```bash
   sudo curl -fsSL https://gvisor.dev/archive.key | sudo gpg --dearmor --yes -o /usr/share/keyrings/gvisor-archive-keyring.gpg
   echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/gvisor-archive-keyring.gpg] https://gvisor.dev/archive release main" | sudo tee /etc/apt/sources.list.d/gvisor.list
   sudo apt-get update && sudo apt-get install -y runsc
   ```
2. **SubUID/SubGID Konfiguration für `studis`:**
   ```bash
   sudo usermod --add-subuids 100000-165535 --add-subgids 100000-165535 studis
   podman system migrate
   ```
3. **Erstellung des Wrapper-Skripts `/usr/local/bin/podman-dangerzone`:**
   Ein intelligenter Wrapper filtert das inkompatible `--cgroups=disabled` Flag heraus und schaltet die OCI-Runtime dynamisch auf `runsc` mit `--ignore-cgroups`:
   ```bash
   #!/usr/bin/env bash
   set -euo pipefail
   pre_args=()
   post_args=()
   seen_run=0

   for arg in "$@"; do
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
4. **Erstellung des Helper-Wrappers `/usr/local/bin/runsc-ignore-cgroups`:**
   ```bash
   #!/usr/bin/env bash
   exec /usr/bin/runsc --ignore-cgroups "$@"
   ```
5. **Verifikation:** `dangerzone-cli --set-container-runtime /usr/local/bin/podman-dangerzone` ausgeführt. Ein Testdokument `test.txt` wurde erfolgreich und ohne Root-Rechte in `test-safe.pdf` konvertiert.

---

## 4. Vorfall 3: Uptime Kuma `ECONNREFUSED` nach Localhost-Rebinding

### Symptom & Kontext
Nach der Sicherheits-Härtung aller Docker-Services auf `127.0.0.1` zeigten die Uptime Kuma Monitore für Portainer und Dozzle plötzlich den Status **Offline** mit dem Fehler:
`connect ECONNREFUSED <SERVER_IP>:9443` bzw. `:8080`.

### Ursachenanalyse (Root Cause)
1. **Verschwinden des Host-IP Listeners:** Durch die Rebindung der Container-Ports von `0.0.0.0` auf `127.0.0.1` hört der Linux-Kernel auf der externen Host-IP (`100.x.x.x` / Tailscale-IP) auf diesen Ports nicht mehr zu.
2. **Container Hairpin / Network Namespace Boundary:** Uptime Kuma läuft innerhalb eines isolierten Docker-Container-Netzwerks. Wenn Uptime Kuma versucht, die externe Tailscale-IP oder den MagicDNS-Namen (`<TAILSCALE_DOMAIN>`) aufzurufen, verlässt das Paket die Docker-Bridge, trifft auf das Host-Interface, findet dort aber keinen Listener auf der IP vor (da Tailscale Serve Anfragen nur auf dem `tailscale0`-Interface abfängt und nicht von internen Docker-Bridges).

### Lösung & Implementierung
1. **Container-Direktanbindung via Docker Network Connect:**
   Uptime Kuma wurde direkt in die Docker-Netzwerke der Ziel-Container eingebunden:
   ```bash
   docker network connect bridge uptime-kuma
   docker network connect dozzle_default uptime-kuma
   ```
2. **Verifikation der Netzwerk-Zuweisung:**
   ```bash
   docker inspect uptime-kuma --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
   # Ausgabe: bridge dozzle_default uptime-kuma_default
   ```
3. **Anpassung der Uptime Kuma Monitor-URLs:**
   * **Dozzle:** Umstellung der Ziel-URL auf `http://dozzle:8080` (Zugriff via Container-Name).
   * **Portainer:** Umstellung der Ziel-URL auf `https://172.17.0.2:9443` mit aktivierter Option **"TLS/SSL-Fehler ignorieren"**.
4. **Verifikation:** Beide Monitore sprangen im Dashboard sofort auf **Online (Grün)** um.

---

## 5. Vorfall 4: Docker Default Bridge Container-DNS Inkompatibilität

### Symptom & Kontext
Beim Versuch, Portainer in Uptime Kuma über den Container-Namen `https://portainer:9443` zu konfigurieren, schlug die Namensauflösung fehl (`EAI_AGAIN` / `ENOTFOUND`), obwohl Dozzle unter `http://dozzle:8080` einwandfrei auflöste.

### Ursachenanalyse (Root Cause)
Docker unterscheidet strikt zwischen dem Standard-Netzwerk (`bridge` / `docker0`) und benutzerdefinierten Bridge-Netzwerken (`user-defined bridge networks`):
* **Default Bridge (`bridge`):** Bietet aus Abwärtskompatibilitätsgründen **keinen internen DNS-Server** (`127.0.0.11`). Container können sich nicht über ihren Namen auflösen.
* **User-Defined Bridge (`dozzle_default`):** Aktiviert automatisch den Docker-Embedded-DNS-Resolver. Container-Namen werden dynamisch aufgelöst.

### Lösung & Implementierung
1. **Kurzfristige Lösung:** Nutzung der statischen Container-IP `172.17.0.2` für den Portainer-Monitor auf der Default Bridge.
2. **Nachhaltige IaC-Lösung:** Überführung aller Management-Container in ein gemeinsames, benutzerdefiniertes Docker-Compose-Netzwerk (`management_net`):
   ```yaml
   networks:
     management_net:
       driver: bridge
       name: management_net
   ```
3. **Verifikation:** Nach Re-Deployment löst `https://portainer:9443` auch über den Container-Namen innerhalb von Uptime Kuma auf.

---

## 6. Vorfall 5: Portainer `docker.sock` Volume-Mount & Token Timeout

### Symptom & Kontext
Beim Erstaufruf von Portainer zeigte das Dashboard den Fehler *Unkown environment* oder verweigerte die Verbindung zum lokalen Docker-Daemon. Nach einem Neustart meldete Portainer *The admin password completion timeout has expired*.

### Ursachenanalyse (Root Cause)
1. **Named Volume statt Bind Mount:** Bei der Ersterstellung wurde `/var/run/docker.sock` versehentlich als leeres Docker-Volume anstelle eines Host-Bind-Mounts eingebunden (`Container path is required`).
2. **Portainer Security Timeout:** Portainer deaktiviert aus Sicherheitsgründen die Initialisierungsseite, wenn innerhalb von 5 Minuten nach Container-Start kein Admin-Passwort vergeben wird.

### Lösung & Implementierung
1. **Vollständiges Entfernen des fehlerhaften Containers:**
   ```bash
   docker stop portainer && docker rm portainer
   ```
2. **Neustart mit korrektem Bind-Mount & Volume-Persistence:**
   ```bash
   docker run -d      -p 127.0.0.1:9443:9443      --name portainer      --restart=always      -v /var/run/docker.sock:/var/run/docker.sock      -v portainer_data:/data      portainer/portainer-ce:lts
   ```
3. **Verifikation:**
   ```bash
   docker inspect portainer --format '{{ json .Mounts }}'
   ```
   *Ergebnis:* `"Type":"bind"`, `"Source":"/var/run/docker.sock"`. Das Dashboard startete fehlerfrei und schloss die Initialisierung ab.

---

## 7. Vorfall 6: Syncthing Sync-Schleife & Rechte-Blockade auf `.stignore`

### Symptom & Kontext
1. Nach der Einrichtung der Syncthing-Ordnerpaare führte das Ablegen einer Datei in `/srv/dangerzone/inbox` zu einer Endlos-Synchronisationsschleife.
2. Das Editieren von `.stignore`-Dateien durch den Syncthing-User `studis` schlug fehl.

### Ursachenanalyse (Root Cause)
1. **Fehlende Ignore-Regeln:** Da Dangerzone verarbeitete Dateien mit dem Suffix `-safe.pdf` direkt im Ausgabeordner speichert und Quell-Dateien verschiebt, synchronisierte Syncthing die temporären Arbeitsdateien (`.syncthing.*.tmp`) zurück, was den `systemd.path`-Watcher erneut auslöste.
2. **Root-Ownership auf `.stignore`:** Die Ignore-Dateien wurden mit `sudo tee` angelegt und gehörten dem Benutzer `root:root` (`-rw-r--r--`). Der unprivilegierte Syncthing-Dienst (`studis`) konnte diese Dateien nicht aktualisieren.

### Lösung & Implementierung
1. **Rechte-Korrektur auf dem Server:**
   ```bash
   sudo chown -R studis:studis /srv/dangerzone/inbox/.stignore /srv/dangerzone/outbox/.stignore
   ```
2. **Deklaration präziser `.stignore`-Filter:**
   * `/srv/dangerzone/inbox/.stignore`:
     ```text
     .syncthing.*
     *.tmp
     *-safe.pdf
     ```
   * `/srv/dangerzone/outbox/.stignore`:
     ```text
     .syncthing.*
     *.tmp
     ```
3. **Verifikation:** Testdateien werden vom Client empfangen, verarbeitet und als `-safe.pdf` zurückgesendet, ohne eine erneute Verarbeitungs-Schleife auszulösen.

---

## 8. Systemische Lerneffekte & FISI-Kernkompetenzen

| Troubleshooting-Domäne | Aufgetretenes Problem | Erlangte Systemintegrations-Kompetenz |
| :--- | :--- | :--- |
| **Bootloader & Storage** | Kernel-Panic bei USB-losem Boot | Tiefes Verständnis von GRUB2-Parametern (`toram`), NTFS-Mounts & In-Memory RootFS. |
| **Containerization & OCI** | Podman Exit Code 125 (`cgroups`) | Beherrschung von OCI-Runtimes (`runsc` vs. `runc`), Linux-Namespaces & SubUID/SubGID-Härtung. |
| **Container Networking** | `ECONNREFUSED` auf Host-IP | Expertise in Docker Network Isolation, Split-Horizon Traffic-Flow & Bridge-Routing. |
| **Docker Engine Internals** | Bridge DNS-Fehlschlag | Verständnis des Docker Embedded DNS-Resolvers (`127.0.0.11`) vs. Legacy `docker0`. |
| **Automation & Storage** | Syncthing-Loop & Rechte-Sperre | Handhabung von Systemd-Path-Watchern, Linux-Berechtigungsstrukturen (`chown`) & Sync-Ignore-Patterns. |

---
