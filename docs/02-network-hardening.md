# Network Hardening, Mesh-VPN & Private HTTPS Migration Guide

Dieses Dokument behandelt die schrittweise Netzwerk-Härtung, den Aufbau einer Zero-Trust-Architektur und die Migration verschlüsselter HTTPS-Endpunkte für den Debian 13 Home Server (`lab`). Ziel dieser Implementierung ist die vollständige Elimination öffentlicher Angriffsflächen bei gleichzeitigem, sicherem Remote-Zugriff über das verschlüsselte Mesh-VPN **Tailscale** und automatische TLS-Terminierung via **Tailscale Serve**.

---

## 1. Architektur- & Sicherheitsphilosophie (Zero-Trust)

Das Netzwerkkonzept des Homelabs folgt dem strengen **Zero-Trust-Prinzip** (Least-Privilege Network Access). Der Server ist zu keinem Zeitpunkt direkt über eine öffentliche IP-Adresse oder Port-Weiterleitung (*Port Forwarding*) im Internet erreichbar.

```text
 Client-Geräte (Surface Laptop / Android Mobilgeräte)
       │
       ▼ (Encrypted WireGuard Tunnel via Tailscale Overlay Network)
 ┌────────────────────────────────────────────────────────────────────────┐
 │ Debian 13 Server ("lab")                                               │
 │                                                                        │
 │ [Tailscale Interface: tailscale0] ──► MagicDNS: lab.<tailnet>.ts.net   │
 │                                                                        │
 │  ┌──────────────────────────────────────────────────────────────────┐  │
 │  │ Tailscale Serve (Reverse HTTPS Proxy & TLS Termination)          │  │
 │  └──────┬───────────────┬────────────────┬──────────────┬───────────┘  │
 │         │               │                │              │              │
 │         ▼               ▼                ▼              ▼              │
 │    Portainer       Uptime Kuma        Dozzle        Navidrome          │
 │   (127.0.0.1:9443) (127.0.0.1:3001) (127.0.0.1:8080) (127.0.0.1:4533)    │
 └────────────────────────────────────────────────────────────────────────┘
```

### Kernelemente der Sicherheitsarchitektur
1. **Keine externen Port-Öffnungen:** Das Heimnetzwerk (WLAN/LAN auf `wlp2s0`) besitzt 0 freigegebene Inbound-Ports in der Firewall.
2. **Abschottung auf Socket-Ebene (`127.0.0.1`):** Sämtliche Container-Dienste lauschen exklusiv an der lokalen Loopback-Schnittstelle.
3. **Verschlüsselter Transport & Zertifikate:** Der Zugriff erfolgt ausnahmslos verschlüsselt über HTTPS mit automatischen TLS-Zertifikaten von Let's Encrypt via Tailscale Serve.
4. **Resilienz gegen dynamische ISP-IPs:** Die Namensauflösung läuft stabil über Tailscale MagicDNS (`lab.<tailnet>.ts.net`), wodurch wechselnde öffentliche IPv4-Adressen keine Verbindungsabbrüche verursachen.

---

## 2. Mesh-VPN Basis-Einrichtung (Tailscale & MagicDNS)

Die Anbindung des Debian-Servers an das private Overlay-Netzwerk erfolgt über Tailscale, welches auf dem WireGuard-Protokoll basiert.

### 2.1 Installation & Knotenanmeldung
Auf dem Debian-Host (`lab`) wird das offizielle Tailscale-Repository eingebunden und der Daemon gestartet:

```bash
# Installieren von Tailscale über das offizielle Shell-Skript
curl -fsSL https://tailscale.com/install.sh | sudo sh

# Starten des Tailscale-Daemons und Verbinden mit dem Tailnet
sudo tailscale up
```

Nach der Authentifizierung über den geprinteten SSO-Link wird der Server im Tailscale Admin Console registriert.

### 2.2 Status- & IP-Verifikation
Die erfolgreiche Einbindung in das Mesh-Netzwerk wird auf dem Host geprüft:

```bash
# Anzeigen des Tailscale-Netzwerkstatus
tailscale status

# Abfragen der zugewiesenen privaten IPv4-Adresse (100.x.y.z Bereich)
tailscale ip -4
```

---

## 3. Localhost-Socket-Härtung (`127.0.0.1`)

In der initialen Testphase lauschten einige Web-Oberflächen noch direkt auf der Tailscale-IP (`100.113.162.36`) oder allen Schnittstellen (`0.0.0.0`). Um jegliche direkte, unverschlüsselte Netzwerkerreichbarkeit zu unterbinden, wurden alle Docker-Container auf reine Loopback-Bindungen umgestellt.

### 3.1 Container-Inventar & Rebinding-Übersicht

| Dienst | Alt-Bindung (Vor Härtung) | Gehärtete Loopback-Bindung | Protokoll / Pfad |
| :--- | :--- | :--- | :--- |
| **Navidrome** | `100.113.162.36:4533` | `127.0.0.1:4533:4533` | Docker Compose (`/opt/navidrome`) |
| **Portainer** | `100.113.162.36:9443` | `127.0.0.1:9443:9443` | Standalone Docker Container |
| **Dozzle** | `100.113.162.36:8080` | `127.0.0.1:8080:8080` | Docker Compose (`dozzle_default`) |
| **Uptime Kuma** | `100.113.162.36:3001` | `127.0.0.1:3001:3001` | Docker Compose (`kuma_data`) |
| **Syncthing Web UI** | `127.0.0.1:8384` | `127.0.0.1:8384` | Systemd User Service |

### 3.2 Ausführung der Umstellung

#### Navidrome Loopback-Bindung via Compose
```bash
# Anpassen der Port-Bindung in der docker-compose.yml
sed -i 's/100\.113\.162\.36:4533:4533/127.0.0.1:4533:4533/' /opt/navidrome/docker-compose.yml

# Container mit neuer Konfiguration neu starten
cd /opt/navidrome && sudo docker compose up -d
```

#### Portainer Loopback-Recreation
Da Portainer als Standalone-Container ohne Compose läuft, wird der Container gestoppt, entfernt und unter Erhalt des Daten-Volumes `portainer_data` neu gestartet:

```bash
# Altes Container-Gebilde stoppen und entfernen
sudo docker stop portainer && sudo docker rm portainer

# Neu starten mit expliziter 127.0.0.1 Bindung
sudo docker run -d   -p 127.0.0.1:9443:9443   --name portainer   --restart=always   -v /var/run/docker.sock:/var/run/docker.sock   -v portainer_data:/data   portainer/portainer-ce:lts
```

---

## 4. Reverse Proxying & HTTPS-Terminierung via Tailscale Serve

Nachdem alle Dienste exklusiv an `127.0.0.1` gebunden wurden, übernimmt **Tailscale Serve** die Funktion des Reverse Proxys und führt die TLS-Terminierung durch.

### 4.1 Vorteile von Tailscale Serve gegenüber traditionellen Proxys
* **Zero Configuration Certs:** Automatische Beschaffung und Erneuerung von Let's Encrypt TLS-Zertifikaten für MagicDNS-Hostnamen.
* **Kein Konflikt mit Host-Webservern:** Auf dem Host existierende Webserver (z. B. Apache/Plinth auf Port 80/443 auf `wlp2s0`) kollidieren nicht mit Tailscale Serve, da Tailscale den Traffic direkt auf dem `tailscale0`-Tunnelinterface abfängt.
* **Dedizierte HTTPS-Ports:** Vermeidet unsaubere Subpath-Rewrites (`/portainer`, `/kuma`), die bei vielen modernen Web-Apps Asset-Ladefehler auslösen.

### 4.2 Starten der HTTPS-Proxy-Routen
Die Proxy-Regeln werden im Hintergrund (`--bg`) aktiviert:

```bash
# 1. Navidrome (HTTPS Port 443 -> Localhost 4533)
sudo tailscale serve --bg 4533

# 2. Uptime Kuma (HTTPS Port 3001 -> Localhost 3001)
sudo tailscale serve --bg --https=3001 http://127.0.0.1:3001

# 3. Dozzle Log Viewer (HTTPS Port 8080 -> Localhost 8080)
sudo tailscale serve --bg --https=8080 http://127.0.0.1:8080

# 4. Portainer Admin (HTTPS Port 9443 -> Localhost HTTPS 9443 mit self-signed Pass-Through)
sudo tailscale serve --bg --https=9443 https+insecure://127.0.0.1:9443
```

> **Hinweis zu `https+insecure://`:** Portainer nutzt intern bereits ein selbstsigniertes TLS-Zertifikat auf Port 9443. Das Flag `https+insecure://` weist Tailscale Serve an, das interne Upstream-Zertifikat zu akzeptieren, während nach außen hin gegenüber dem Tailnet ein valides Let's Encrypt Zertifikat präsentiert wird.

### 4.3 Verifikation der aktiven Serve-Routen
Der Status aller eingerichteten Proxy-Pfade wird überprüft:

```bash
# Abfragen des Tailscale Serve Status
tailscale serve status
```

**Erwartete Ausgabe:**
```text
https://lab.<tailnet>.ts.net (tailnet only)
|-- / proxy http://127.0.0.1:4533

https://lab.<tailnet>.ts.net:3001 (tailnet only)
|-- / proxy http://127.0.0.1:3001

https://lab.<tailnet>.ts.net:8080 (tailnet only)
|-- / proxy http://127.0.0.1:8080

https://lab.<tailnet>.ts.net:9443 (tailnet only)
|-- / proxy https+insecure://127.0.0.1:9443
```

---

## 5. Host Firewall-Zonierung (`firewalld`)

Neben der Socket-Bindung stellt die System-Firewall (`firewalld`) sicher, dass der Netzwerkverkehr streng getrennt verarbeitet wird.

### 5.1 Zonen-Zuordnung
* **`external` (Default-Zone auf `wlp2s0` Wi-Fi):** Keine offenen Ports (`ports:` ist leer). Blockiert sämtliche unaufgeforderten eingehenden Verbindungen aus dem lokalen Heimnetz.
* **`trusted` (Interface `tailscale0`):** Das virtuelle VPN-Interface ist der vertrauenswürdigen Zone zugeordnet.
* **`docker` (Virtuelle Bridges `docker0`, `br-*`):** Handhabt den internen Container-Netzwerkverkehr.

### 5.2 Skript zur Firewall-Härtung (`setup-firewalld.sh`)

```bash
#!/usr/bin/env bash
set -euo pipefail

echo "=== Konfiguriere firewalld Härtung ==="

# 1. Interface tailscale0 der Zuweisung 'trusted' zuordnen
sudo firewall-cmd --permanent --zone=trusted --add-interface=tailscale0

# 2. Entfernen temporärer Freigaben aus der externen Zone
sudo firewall-cmd --permanent --zone=external --remove-port=4533/tcp 2>/dev/null || true
sudo firewall-cmd --permanent --zone=external --remove-port=3001/tcp 2>/dev/null || true
sudo firewall-cmd --permanent --zone=external --remove-port=8080/tcp 2>/dev/null || true
sudo firewall-cmd --permanent --zone=external --remove-port=9443/tcp 2>/dev/null || true

# 3. Firewall neu laden
sudo firewall-cmd --reload

echo "=== Firewall erfolgreich gehärtet ==="
```

---

## 6. Kernel-Socket-Auditing & Verifikation

Ein zentraler Bestandteil des professionellen Systembetriebs ist die Verifikation der vorgenommenen Härtungsmaßnahmen auf Kernel-Ebene.

### 6.1 Pruefung der listening Sockets auf dem Host (`ss -tlnp`)
Um zu beweisen, dass keine Dienst-Ports mehr auf der öffentlichen oder privaten IP-Adresse lauschen, wird ein Socket-Audit durchgeführt:

```bash
# Prüfung: Es darf KEIN Dienst auf der Tailscale-IP lauschen
sudo ss -tlnp | grep -E '100\.113\.162\.36:(3001|8080|9443|4533)'
```
*Ergebnis:* **Keine Ausgabe (Empty Return).** Dies bestätigt, dass direkte IP-Verbindungen auf Netzwerkebene abgewiesen werden.

```bash
# Prüfung der Localhost-Bindung
sudo ss -tlnp | grep -E '127\.0\.0\.1:(3001|8080|9443|4533)'
```
*Ergebnis:*
```text
LISTEN 0 4096 127.0.0.1:3001 0.0.0.0:* users:(("docker-proxy",pid=...))
LISTEN 0 4096 127.0.0.1:4533 0.0.0.0:* users:(("docker-proxy",pid=...))
LISTEN 0 4096 127.0.0.1:8080 0.0.0.0:* users:(("docker-proxy",pid=...))
LISTEN 0 4096 127.0.0.1:9443 0.0.0.0:* users:(("docker-proxy",pid=...))
```

### 6.2 External Connectivity Test von Surface Laptop (PowerShell)
Vom Windows-Client aus wird die Unerreichbarkeit des unverschlüsselten Direktports getestet:

```powershell
Test-NetConnection -ComputerName 100.113.162.36 -Port 4533
```
*Ergebnis:* `TcpTestSucceeded : False` (Verbindung wird sauber abgelehnt).

---

## 7. Troubleshooting & Problembehebung

Wiederkehrende Herausforderungen während der Netzwerkmigration und deren Ursachenanalysen:

### Problem 1: `Access denied: serve config denied` bei Aufruf von `tailscale serve`
* **Symptom:** Ausführung von `tailscale serve --bg ...` als Standardbenutzer `studis` schlägt fehl mit der Fehlermeldung `sending serve config: Access denied: serve config denied`.
* **Ursache:** Standardmäßig darf nur `root` die Tailscale-Routing-Tabellen verändern.
* **Lösung:** Ausführung mit `sudo` oder einmalige Rechteldegradation über den Befehl:
  ```bash
  sudo tailscale set --operator=$USER
  ```

### Problem 2: `Serve is not enabled on your tailnet`
* **Symptom:** Tailscale Serve bricht beim Starten mit einem Hinweis auf die Admin Console ab.
* **Ursache:** Die HTTPS-Zertifikatsausstellung via Let's Encrypt muss einmalig global im Tailscale Admin Console bestätigt werden.
* **Lösung:** Aufrufen des im Terminal ausgegebenen Aktivierungs-Links (`https://login.tailscale.com/f/serve?node=...`) im Surface Browser und Klicken auf **Enable**. Anschließend erneuter Aufruf der `tailscale serve` Befehle.

### Problem 3: Uptime Kuma `ECONNREFUSED` auf der Tailscale-IP (Hairpinning-Problem)
* **Symptom:** Nach dem Umstellen von Portainer und Dozzle auf Localhost zeigte Uptime Kuma den Status **Offline** mit dem Fehler `connect ECONNREFUSED 100.113.162.36:9443`.
* **Ursache:** Uptime Kuma läuft innerhalb eines isolierten Docker-Bridge-Netzwerks. Pakete, die an die externe Tailscale-IP des Hosts gerichtet sind, scheitern beim "Hairpinning" zurück in das Host-Loopback-Interface (`tailscale0`), da dort Docker-Proxy nicht lauscht. Zudem unterstützt das Standard-Docker-Netzwerk (`bridge`) keine automatische Container-Namensauflösung.
* **Lösung:**
  1. Verbinden des `uptime-kuma` Containers mit den Netzwerken der Ziel-Container:
     ```bash
     sudo docker network connect bridge uptime-kuma
     sudo docker network connect dozzle_default uptime-kuma
     ```
  2. Umstellen der Monitoring-URLs in der Uptime Kuma Web-Oberfläche auf direkte Container-Kommunikation:
     * **Portainer:** `https://172.17.0.2:9443` (mit aktivierter Option **TLS/SSL-Fehler ignorieren**).
     * **Dozzle:** `http://dozzle:8080` (nutzt interner Docker DNS im benutzerdefinierten Network `dozzle_default`).

---

## 8. Lessons Learned & FISI-Relevanz

1. **Defense-in-Depth ist mehr als Firewall-Regeln:** Die Kombination aus Loopback-Socket-Binding (`127.0.0.1`), Inbound-Firewalling (`firewalld`) und verschlüsselter Tunnelung (`Tailscale WireGuard`) bietet Schutz auf mehreren Ebenen (*Defense in Depth*).
2. **Entkopplung von Netzinfrastruktur und Anwendung:** Durch Tailscale MagicDNS bleibt der Zugriff auf Dienste auch bei dynamischen IP-Wechseln des Internetanbieters ohne manuelle Eingriffe stabil.
3. **Container-Netzwerk-Hairpinning beachten:** Interne Überwachungsdienste (wie Uptime Kuma) sollten Container-Ressourcen stets über interne Docker-Netzwerke auflösen anstatt den Umweg über externe IP-Adressen oder Tunnel-Interfaces zu nehmen.
