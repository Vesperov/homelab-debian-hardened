# Container-Infrastruktur & Management-Stack Guide

Ein umfassender technischer Leitfaden für den Aufbau, die Absicherung und das Troubleshooting des Container-Management-Stacks auf einem **Debian 13 (Trixie)** Home-Server. Dieses Dokument behandelt die Bereitstellung von **Portainer CE**, **Dozzle**, **Uptime Kuma** und **Navidrome**, die strikte **Localhost-Socket-Härtung (`127.0.0.1`)**, die Funktionsweise von Docker-Netzwerken sowie detaillierte Root-Cause-Analysen gelöster Betriebs-Störungen.

---

## 📋 Inhaltsverzeichnis
- [1. Architektur & Service-Übersicht](#1-architektur--service-übersicht)
- [2. Management-Stack Deployment (Infrastructure-as-Code)](#2-management-stack-deployment-infrastructure-as-code)
  - [2.1 Portainer CE (Container- & Stack-Verwaltung)](#21-portainer-ce-container---stack-verwaltung)
  - [2.2 Dozzle (Echtzeit-Log-Viewer)](#22-dozzle-echtzeit-log-viewer)
  - [2.3 Uptime Kuma (System- & Dienst-Monitoring)](#23-uptime-kuma-system---dienst-monitoring)
  - [2.4 Navidrome (Subsonic-kompatibler Musik-Server)](#24-navidrome-subsonic-kompatibler-musik-server)
- [3. Netzwerk-Topologie & Socket-Härtung (`127.0.0.1`)](#3-netzwerk-topologie--socket-härtung-127001)
- [4. Docker-DNS & Inter-Container-Kommunikation](#4-docker-dns--inter-container-kommunikation)
- [5. Troubleshooting & Incident-Logs](#5-troubleshooting--incident-logs)
- [6. Verifikations- & Audit-Befehle](#6-verifikations---audit-befehle)

---

## 1. Architektur & Service-Übersicht

Der Container-Stack wird mit Docker Engine (Standalone & Docker Compose) unter Debian 13 betrieben. Zur Durchsetzung des **Least-Privilege-Netzwerkmodells** ist kein Dienst direkt an öffentliche Schnittstellen oder das lokale Subnetz (`0.0.0.0`) gebunden. 

```text
 ┌───────────────────────────────────────────────────────────────────────────┐
 │ Debian 13 Host ("lab")                                                    │
 │                                                                           │
 │  ┌─────────────────────────────────────────────────────────────────────┐  │
 │  │ Tailscale Serve (HTTPS Reverse Proxy / TLS Termination)             │  │
 │  └───────┬──────────────┬───────────────┬────────────────┬─────────────┘  │
 │          │              │               │                │                │
 │          ▼              ▼               ▼                ▼                │
 │     Portainer      Uptime Kuma       Dozzle          Navidrome            │
 │   127.0.0.1:9443  127.0.0.1:3001  127.0.0.1:8080   127.0.0.1:4533          │
 │   (Docker Sock)   (kuma_data)     (Docker Sock)    (Read-Only Music)      │
 │          │              │               │                                 │
 │   ┌──────┴──────────────┴───────────────┴──────────────────────────────┐  │
 │   │ Docker Internal Networks (bridge, dozzle_default, kuma_default)     │  │
 │   └────────────────────────────────────────────────────────────────────┘  │
 └───────────────────────────────────────────────────────────────────────────┘
```

### Service-Matrix

| Dienst | Zweck | Interne Container-Ports | Host Bind (Härtegrad) | Externe HTTPS-Route (Tailscale) |
| :--- | :--- | :--- | :--- | :--- |
| **Portainer CE** | Container-, Stack- & Image-Verwaltung | `9443/tcp` (HTTPS) | `127.0.0.1:9443` | `https://<TAILSCALE_MAGICDNS>:9443` |
| **Dozzle** | Lightweight Live-Log-Monitoring | `8080/tcp` (HTTP) | `127.0.0.1:8080` | `https://<TAILSCALE_MAGICDNS>:8080` |
| **Uptime Kuma** | Dienst-Verfügbarkeit & Push-Heartbeats | `3001/tcp` (HTTP) | `127.0.0.1:3001` | `https://<TAILSCALE_MAGICDNS>:3001` |
| **Navidrome** | Subsonic-kompatibles Audio-Streaming | `4533/tcp` (HTTP) | `127.0.0.1:4533` | `https://<TAILSCALE_MAGICDNS>` (Port 443) |

---

## 2. Management-Stack Deployment (Infrastructure-as-Code)

### 2.1 Portainer CE (Container- & Stack-Verwaltung)
Portainer wird als Standalone-Container bereitgestellt. Der Docker-Daemon-Socket wird explizit als Bind-Mount eingehängt, damit Portainer die Container des Hosts steuern kann.

```bash
docker run -d \
  --name portainer \
  --restart=always \
  -p 127.0.0.1:9443:9443 \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -v portainer_data:/data \
  portainer/portainer-ce:lts
```

* **Sicherheits-Feature:** Das Admin-Passwort muss innerhalb von 5 Minuten nach Container-Start gesetzt werden. Verstreicht dieses Zeitfenster, sperrt sich das Setup aus Sicherheitsgründen und der Container muss neu gestartet werden.

### 2.2 Dozzle (Echtzeit-Log-Viewer)
Dozzle benötigt Lesezugriff auf den Docker-Socket, um Log-Streams in Echtzeit über ein schlankes Web-Interface auszugeben.

```yaml
# docker/management-stack/dozzle-compose.yml
version: '3.8'

services:
  dozzle:
    image: amir20/dozzle:latest
    container_name: dozzle
    restart: unless-stopped
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock:ro
      - dozzle_data:/data

volumes:
  dozzle_data:
```

### 2.3 Uptime Kuma (System- & Dienst-Monitoring)
Uptime Kuma führt HTTP/HTTPS-Status-Checks aus und empfängt Push-Heartbeats von Hintergrund-Diensten.

```yaml
# docker/management-stack/uptime-kuma-compose.yml
version: '3.8'

services:
  uptime-kuma:
    image: louislam/uptime-kuma:1
    container_name: uptime-kuma
    restart: unless-stopped
    ports:
      - "127.0.0.1:3001:3001"
    volumes:
      - kuma_data:/app/data

volumes:
  kuma_data:
```

### 2.4 Navidrome (Subsonic-kompatibler Musik-Server)
Navidrome wird mit schreibgeschütztem Zugriff (`ro`) auf die Musikbibliothek betrieben, um versehentliches Löschen oder Verändern von Mediendateien durch den Container zu verhindern.

```yaml
# docker/navidrome/docker-compose.yml
version: '3.8'

services:
  navidrome:
    image: deluan/navidrome:latest
    container_name: navidrome
    restart: unless-stopped
    user: "1000:1000"
    ports:
      - "127.0.0.1:4533:4533"
    environment:
      ND_SCANSCHEDULE: 1h
      ND_LOGLEVEL: info
      ND_BASEURL: ""
    volumes:
      - /opt/navidrome/data:/data
      - /srv/music:/music:ro
```

---

## 3. Netzwerk-Topologie & Socket-Härtung (`127.0.0.1`)

Standardmäßig bindet Docker veröffentlichte Container-Ports an `0.0.0.0` (alle IPv4-Schnittstellen). Dies würde dazu führen, dass Admin-Oberflächen unverschlüsselt im lokalen WLAN/LAN erreichbar sind.

### Härtungskonzept
1. **Implizites Isolationing:** Durch Voranstellen von `127.0.0.1:` in der `ports:`-Definition lauscht der `docker-proxy` Prozess ausschließlich am Loopback-Interface.
2. **Socket-Verifikation:**
   ```bash
   sudo ss -tlnp | grep -E ':(9443|8080|3001|4533)'
   ```
   *Erwartetes Ergebnis:*
   ```text
   LISTEN 0 4096 127.0.0.1:9443 0.0.0.0:* users:(("docker-proxy",pid=...))
   LISTEN 0 4096 127.0.0.1:8080 0.0.0.0:* users:(("docker-proxy",pid=...))
   LISTEN 0 4096 127.0.0.1:3001 0.0.0.0:* users:(("docker-proxy",pid=...))
   LISTEN 0 4096 127.0.0.1:4533 0.0.0.0:* users:(("docker-proxy",pid=...))
   ```
3. **Erreichbarkeit:** Externe Verbindungen erfolgen verschlüsselt über **Tailscale Serve** HTTPS-Endpunkte.

---

## 4. Docker-DNS & Inter-Container-Kommunikation

Ein zentrales Thema bei der Container-Orchestrierung ist der Unterschied zwischen dem Standard-Bridge-Netzwerk (`bridge`) und benutzerdefinierten Bridge-Netzwerken (`user-defined bridge`).

### Der Docker Embedded DNS-Server (`127.0.0.11`)

```text
 ┌─────────────────────────────────────────────────────────────────────────────┐
 │ Custom Docker Network (z. B. dozzle_default)                                │
 │                                                                             │
 │  ┌───────────────┐     DNS Query: "dozzle"      ┌────────────────────────┐  │
 │  │ Uptime Kuma   ├─────────────────────────────►│ Embedded DNS Resolver  │  │
 │  │ Container     │◄─────────────────────────────┤ (127.0.0.11)           │  │
 │  └───────────────┘     Resolves: 172.19.0.2     └────────────────────────┘  │
 └─────────────────────────────────────────────────────────────────────────────┘
```

* **Default `bridge` Network (`docker0`):**
  * Entwickelt für Abwärtskompatibilität.
  * **Keine automatische Namensauflösung:** Container können sich untereinander **nicht** über den Containernamen auflösen (z. B. schlägt `ping portainer` fehl).
  * Kommunikation ist nur über die direkte IP-Adresse (z. B. `172.17.0.2`) möglich.
* **User-Defined Bridge Networks:**
  * Docker aktiviert den internen DNS-Resolver unter `127.0.0.11`.
  * **Automatische Service-Discovery:** Container lösen sich gegenseitig über Containernamen auf (z. B. `http://dozzle:8080`).

---

## 5. Troubleshooting & Incident-Logs

### Incident 1: Portainer docker.sock Bind-Mount vs. Volume & Setup-Token-Timeout

#### Problem-Beschreibung
Beim Erststart von Portainer konnte keine Verbindung zum lokalen Docker-Daemon hergestellt werden. zudem erschien bei der Admin-Einrichtung die Fehlermeldung:
New installation security timeout - restart Portainer to reset the timer.

#### Root-Cause-Analyse
1. Bei der manuellen Container-Erstellung in der GUI wurde /var/run/docker.sock fälschlicherweise als anonymes Docker-Volume statt als Host-Bind-Mount eingehängt.
2. Nach dem Container-Neustart verstrich das 5-Minuten-Sicherheitsfenster, bevor das Formular abgeschickt wurde.

#### Lösung & Befehle
1. Alten Container stoppen und entfernen: docker stop portainer && docker rm portainer
2. Sauberen Re-Run mit korrektem Bind-Mount und Localhost-Bind ausführen.
3. Neues Setup-Token aus den Logs auslesen: docker logs portainer --tail 20

*Ergebnis:* Das Token wurde im Browser eingegeben und der Admin-Zugang erfolgreich konfiguriert.

---

### Incident 2: Dozzle /data Volume-Fehler & Einrichtungs-Assistent

#### Problem-Beschreibung
Nach dem Start zeigte Dozzle bei jedem Aufruf erneut den Einrichtungs-Assistenten an ("Anmeldung aktivieren"). In Portainer erschien beim Editieren des Containers die Warnung: Container path is required.

#### Root-Cause-Analyse
Dozzle speichert Benutzerdaten und Logins unter /data. Da /data nicht als fortlaufendes Volume gemountet war, gingen alle Einstellungen beim Neustart verloren. Zudem blockierte ein leeres Volume-Feld im Portainer-Formular das Redeployment.

#### Lösung & Befehle
1. Im Portainer-Formular das leere Volume-Feld entfernen.
2. Ein benanntes Volume dozzle_data an den Container-Pfad /data binden.
3. Den Assistenten abschließen oder explizit "Ohne Anmeldung fortfahren" wählen, da die Authentifizierung bereits durch das geschützte Tailnet abgedeckt ist.

---

### Incident 3: Uptime Kuma ECONNREFUSED & Host-Hairpinning auf Bridge-Netzwerken

#### Problem-Beschreibung
In Uptime Kuma schlugen die HTTP-Checks für Portainer und Dozzle fehl mit der Fehlermeldung:
connect ECONNREFUSED <SERVER_IP>:9443 bzw. Could not resolve host: <TAILSCALE_MAGICDNS>.

```text
 [ Uptime Kuma Container ] ──► Attempts check on Tailscale IP (<SERVER_IP>:9443)
                                 │
                                 ▼ (Fails inside Docker Bridge)
                             [ ECONNREFUSED ] 
                             (Reason: Container traffic hits internal bridge, 
                             where ports are bound strictly to 127.0.0.1 on the host)
```

#### Root-Cause-Analyse
1. **Loopback-Isolierung:** Da Portainer und Dozzle an 127.0.0.1 gebunden sind, antwortet der docker-proxy nur auf Anfragen, die das Loopback-Interface des Hosts erreichen.
2. **Hairpinning-Problem:** Anfragen aus einem Docker-Bridge-Netzwerk an die externe Tailscale-IP des Hosts (<SERVER_IP>) werden vom Kernel nicht an das Localhost-Interface zurückgeschleift.
3. **DNS-Limits:** Der Standard-Bridge docker0 fehlt die Namensauflösung für Dienst-Namen.

#### Lösung & Befehle
Uptime Kuma wurde nachträglich mit allen relevanten Docker-Netzwerken verbunden, um die Dienste direkt über interne Pfade abzufragen:

```bash
# 1. Netzwerk-Namen ermitteln
docker inspect portainer --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
# Ausführung gibt aus: bridge

docker inspect dozzle --format '{{range $k,$v := .NetworkSettings.Networks}}{{$k}} {{end}}'
# Ausführung gibt aus: dozzle_default

# 2. Uptime Kuma mit beiden Netzwerken verbinden
docker network connect bridge uptime-kuma
docker network connect dozzle_default uptime-kuma

# 3. Uptime Kuma Konfiguration in der Web-GUI anpassen:
# - Portainer Monitor: URL = https://172.17.0.2:9443 (mit Option "TLS/SSL-Fehler ignorieren" aktiv)
# - Dozzle Monitor:    URL = http://dozzle:8080 (via Docker DNS über dozzle_default)
```
*Ergebnis:* Beide Status-Badges in Uptime Kuma sprangen sofort auf grün (**Online**).

---

### Incident 4: Systemd-Push-Heartbeat Integration für Hintergrund-Dienste

#### Problem-Beschreibung
Die automatisierte Hintergrund-Pipeline sollte bei erfolgreicher Verarbeitung einen Push-Heartbeat an Uptime Kuma senden. Der initial konfigurierte Hostname `kuma.lan` konnte jedoch vom Server nicht aufgelöst werden (`curl: (6) Could not resolve host`).

#### Root-Cause-Analyse
Es existierte kein lokaler DNS-Eintrag für `kuma.lan`. Der Uptime Kuma Push-Monitor war unter der lokalen Loopback-Adresse des Hosts erreichbar.

#### Lösung & Befehle
1. Erstellen eines Push-Monitors in Uptime Kuma und Kopieren des generierten Push-Tokens (`<PUSH_TOKEN>`).
2. Konfiguration eines Systemd-Drop-in-Overrides für den Hintergrund-Dienst:

```bash
# 1. Systemd Override-Ordner erstellen
sudo mkdir -p /etc/systemd/system/doc-pipeline.service.d

# 2. Umgebungsvariable KUMA_PUSH_URL in override.conf definieren
# (Beispiel: Environment=KUMA_PUSH_URL=http://127.0.0.1:3001/api/push/<PUSH_TOKEN>)

# 3. Berechtigungen anpassen & Daemon neu laden
sudo chmod 600 /etc/systemd/system/doc-pipeline.service.d/override.conf
sudo systemctl daemon-reload

# 4. Push-URL direkt mit curl testen
curl -fsS --max-time 5 "http://127.0.0.1:3001/api/push/<PUSH_TOKEN>?status=up&msg=test"
```
*Ergebnis:* Der Befehl gibt `{"ok":true}` zurück und der Status-Monitor in Uptime Kuma wechselt auf **Up**.

---

## 6. Verifikations- & Audit-Befehle

Zur regelmäßigen Überprüfung des Systemzustands dienen folgende Diagnose-Befehle:

### 1. Status & Port-Bindungs-Check aller Container
```bash
docker ps --format 'table {{.Names}}	{{.Status}}	{{.Ports}}'
```

### 2. Kernel-Socket-Audit auf dem Host
```bash
sudo ss -tlnp | grep -E ':(9443|8080|3001|4533)'
```

### 3. Docker-Netzwerk-Zuweisung prüfen
```bash
docker inspect uptime-kuma --format '{{json .NetworkSettings.Networks}}' | jq .
```

### 4. Container-Log-Inspektion via Dozzle
```bash
docker logs --tail 50 dozzle
```
