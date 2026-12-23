# Hardened Debian Home Server & Automated Container Infrastructure

Ein hochsicheres, produktives Homelab-Projekt auf Basis von **Debian 13 (Trixie)**, **Docker/Podman**, **Tailscale Serve** und **systemd**.

## 📋 Inhaltsverzeichnis
- [1. System- & Hardware-Spezifikation](#1-system---hardware-spezifikation)
- [2. USB-lose Betriebssystem-Installation](#2-usb-lose-betriebssystem-installation)
- [3. Netzwerk-Topologie & Härtungskonzept](#3-netzwerk-topologie--härtungskonzept)
- [4. Container-Infrastruktur & Management-Stack](#4-container-infrastruktur--management-stack)
- [5. Automatisierte Dokumenten-Sanitization-Pipeline](#5-automatisierte-dokumenten-sanitization-pipeline)
- [6. Gelöste Herausforderungen & Troubleshooting](#6-gelöste-herausforderungen--troubleshooting)
- [7. System-Audit & Verifikations-Befehle](#7-system-audit--verifikations-befehle)
- [8. Sicherheitshinweise & Platzhalter-Referenz](#8-sicherheitshinweise--platzhalter-referenz)

---

## 1. System- & Hardware-Spezifikation

Das Homelab basiert auf der Weiterverwendung eines ausgemusterten Notebooks als energieeffizienter 24/7-Server.

* **Host-Hardware:** Lenovo IdeaPad
  * **Prozessor:** Intel Core i5-7200U (2 Kerne, 4 Threads, 2.50 GHz Base, 3.10 GHz Turbo)
  * **Arbeitsspeicher:** 8 GB DDR4 RAM
  * **Netzwerk:** Wi-Fi (`wlp2s0`) & Ethernet (`enp3s0`)
* **BIOS/UEFI-Konfiguration:**
  * **Virtualisierung:** Intel VT-x & Intel VT-d im BIOS aktiviert (Voraussetzung für hardwaregestützte Container-Isolation).
  * **Secure Boot:** Auf Custom/Disabled gesetzt zur Kompatibilität mit spezifischen Kernel-Modulen.
* **Power Management Override (systemd):**
  * Verhindern des Standby-Modus bei geschlossenem Laptop-Deckel unter Wechselstrom:
  * Datei: `/etc/systemd/logind.conf`
    ```ini
    [Login]
    HandleLidSwitch=ignore
    HandleLidSwitchExternalPower=ignore
    LidSwitchIgnoreInhibited=no
    ```
  * Übernahme der Konfiguration via `systemctl restart systemd-logind`.

---

## 2. USB-lose Betriebssystem-Installation

Mangels verfügbarem USB-Installationsmedium wurde die Erstinstallation von **Debian 13 (Trixie)** direkt über das bestehende Windows-System via **Grub2Win** realisiert.

### Workflow & Bootloader-Konfiguration
1. **ISO-Bereitstellung:** Ablegen der Debian Netinst ISO unter `C:/grub2/iso/debian-netinst.iso`.
2. **GRUB-Eintrag (`usersection.cfg`):**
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
3. **Durchführung:** 
   * Laden des Installers komplett in den Arbeitsspeicher (`toram`).
   * Vorübergehendes Mounten der NTFS-Quellpartition zur Vermeidung von ISO-Scan-Abbrüchen.
   * Vollständige Festplattenbereinigung und Installation eines minimalen Headless Debian 13 Systems (nur SSH-Server und Standard-Systemwerkzeuge).

---

## 3. Netzwerk-Topologie & Härtungskonzept

Das Netzwerkdesign folgt dem **Zero-Trust-Prinzip**: Der Server ist zu keinem Zeitpunkt direkt aus dem öffentlichen Internet erreichbar. Es existieren **keine Port-Weiterleitungen (Port Forwarding)** im Router.

```text
 Client-Geräte (Windows Laptop / Mobilgeräte)
       │
       ▼ (Verschlüsselter Tailscale WireGuard Overlay-Tunnel)
 ┌────────────────────────────────────────────────────────────────────────┐
 │ Debian 13 Server ("lab")                                               │
 │                                                                        │
 │ [Tailscale Interface: tailscale0] ──► MagicDNS: <TAILSCALE_DOMAIN>     │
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

### 1. Mesh-VPN via Tailscale
* Das Server-Knotenpunkt-Interface `tailscale0` verbindet den Server (`lab`) verschlüsselt mit autorisierten Client-Geräten.
* Zugriff erfolgt exklusiv über verschlüsselte MagicDNS-Hostnamen (`https://<TAILSCALE_MAGICDNS_NAME>.ts.net`).

### 2. Tailscale Serve & HTTPS-Terminierung
* Automatische Generierung und Verlängerung valider Let's Encrypt TLS-Zertifikate über Tailscale.
* Verschlüsselter Aufruf aller internen Admin-Dashboards über dedizierte HTTPS-Ports ohne manuelles Zertifikats-Management.

### 3. Strict Loopback Binding (`127.0.0.1`)
* Sämtliche Docker-Container sind **ausschließlich an die Localhost-Adresse `127.0.0.1` gebunden**.
* Ein direkter Zugriff aus dem lokalen WLAN/LAN (`192.168.x.x`) auf Container-Ports ist technisch unterbunden.

### 4. Firewall-Härtung (`firewalld`)
* **WLAN-Interface (`wlp2s0`):** Zugewiesen zur Zone `external` (**0 offene Ports**). Alle eingehenden Verbindungen werden gedroppt.
* **VPN-Interface (`tailscale0`):** Zugewiesen zur Zone `trusted` (nur autorisierter VPN-Traffic erlaubt).

---

## 4. Container-Infrastruktur & Management-Stack

Die Dienste werden mittels **Docker Compose** verwaltet. Alle Ports sind zur Härtung explizit an `127.0.0.1` gebunden.

### `docker-compose.yml` (Management-Stack)
```yaml
version: '3.8'

services:
  portainer:
    image: portainer/portainer-ce:latest
    container_name: portainer
    restart: unless-stopped
    ports:
      - "127.0.0.1:9443:9443"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock
      - portainer_data:/data

  uptime-kuma:
    image: louislam/uptime-kuma:latest
    container_name: uptime-kuma
    restart: unless-stopped
    ports:
      - "127.0.0.1:3001:3001"
    volumes:
      - kuma_data:/app/data

  dozzle:
    image: amir20/dozzle:latest
    container_name: dozzle
    restart: unless-stopped
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock

volumes:
  portainer_data:
  kuma_data:
```

### Übersicht der bereitgestellten Services

| Dienst | Funktion | Interne Socket-Bindung | Externer Zugriff via Tailscale Serve |
| :--- | :--- | :--- | :--- |
| **Portainer** | Graphical Container Management UI | `127.0.0.1:9443` | `https://<TAILSCALE_MAGICDNS_NAME>.ts.net:9443` |
| **Uptime Kuma** | Infrastructure & Heartbeat Monitoring | `127.0.0.1:3001` | `https://<TAILSCALE_MAGICDNS_NAME>.ts.net:3001` |
| **Dozzle** | Real-time Container Log Streaming | `127.0.0.1:8080` | `https://<TAILSCALE_MAGICDNS_NAME>.ts.net:8080` |
| **Navidrome** | Subsonic Music Streaming Server | `127.0.0.1:4533` | `https://<TAILSCALE_MAGICDNS_NAME>.ts.net:443` |

---

## 5. Automatisierte Dokumenten-Sanitization-Pipeline

Zur sicheren Aufbereitung potenziell schädlicher Dokumente (PDF/Office) wurde eine isolierte, ereignisgesteuerte Pipeline implementiert.

### Pipeline-Architektur
1. **Datei-Inbound:** Synchronisation unbekannter Dokumente vom Client-Laptop via **Syncthing** nach `/srv/dangerzone/inbox`.
2. **Event-Detection:** Eine **systemd Path-Unit** (`dangerzone-inbox.path`) überwacht den Inbound-Ordner auf Verzeichnisänderungen.
3. **Ereignis-Verarbeitung:** Die Path-Unit startet die Service-Unit (`dangerzone-inbox.service`), welche das Verarbeitungsskript ausführt.
4. **Sandboxed Sanitization:** Die Aufbereitung erfolgt über Dangerzone in einem rootless Podman-Container unter gVisor-MicroVM-Isolation (`seccomp.gvisor.json`).
5. **Routing & Monitoring:**
   * Bereinigte PDFs werden nach `/srv/dangerzone/outbox` verschoben (via Syncthing zurück zum Laptop).
   * Verarbeitete Quelldateien wandern nach `/srv/dangerzone/processed`.
   * Bei erfolgreicher Konvertierung wird ein Push-Heartbeat an **Uptime Kuma** gesendet.

---

## 6. Gelöste Herausforderungen & Troubleshooting

### Incident #1: Uptime Kuma `ECONNREFUSED` nach Localhost-Härtung
* **Symptom:** Nach Umstellung aller Docker-Ports von `0.0.0.0` auf `127.0.0.1` zeigten die HTTP-Monitore in Uptime Kuma den Fehler `connect ECONNREFUSED <SERVER_TAILSCALE_IP>:3001`.
* **Ursache:** Der Überwachungs-Traffic von Uptime Kuma lief aus dem Docker-Container heraus auf die Tailscale-IP des Hosts. Da Sockets nur noch an `127.0.0.1` lauschten, wurde der Traffic vom Loopback-Filter blockiert. Zudem bot das Standard-Docker-`bridge`-Netzwerk keine DNS-Auflösung für Container-Namen.
* **Lösung:** 
  1. Anbindung von Uptime Kuma an das bestehende Container-Netzwerk: `docker network connect dozzle_default uptime-kuma`
  2. Umstellung der Uptime Kuma Monitor-URLs auf den internen Docker-Servicenamen: `http://dozzle:8080`.

### Incident #2: Podman Container-Berechtigungsfehler unter cgroups v2
* **Symptom:** Beim Aufruf von Dangerzone in Podman brach der Container ab mit cgroup-v2 Ressourcenbeschränkungs-Fehlern.
* **Ursache:** Konflikt zwischen den Rootless-Benutzerrechten des Ausführungs-Users und den cgroup-v2-Ressourcenbeschränkungen unter Debian 13.
* **Lösung:** Erstellung eines dedizierten Execution-Wrappers unter Nutzung entsprechender Laufzeit-Parameter.

---

## 7. System-Audit & Verifikations-Befehle

Zur Überprüfung des Systemstatus und der Einhaltung der Sicherheitsrichtlinien werden folgende Diagnosebefehle genutzt:

### 1. Kernel Socket-Audit (Prüfung offener Ports)
```bash
ss -tlnp
```
* **Erwartetes Ergebnis:** Kein Prozess lauscht auf 0.0.0.0 oder der öffentlichen WLAN-IP. Alle Docker-Dienste sind strikt an local loopback gebunden.

### 2. Status der Tailscale Serve HTTPS Proxies
```bash
tailscale serve status
```
* **Erwartetes Ergebnis:** Liste aktiver HTTPS-Mappings.

---

## 8. Sicherheitshinweise & Platzhalter-Referenz

Aus Sicherheitsgründen wurden in dieser öffentlichen Dokumentation alle sensiblen Daten und spezifischen Netzwerkkennungen durch generische Platzhalter ersetzt:

| Platzhalter | Bedeutung / Ersetzter Wert |
| :--- | :--- |
| `<TAILSCALE_MAGICDNS_NAME>` | Individueller Tailscale-Host- & Domainname |
| `<SERVER_TAILSCALE_IP>` | Verschlüsselte VPN-IP-Adresse des Servers im Tailnet |
| `<SERVER_LOCAL_IP>` | Lokale IP-Adresse im Heimnetzwerk |
| `<KUMA_PUSH_TOKEN>` | Individueller Secret-Token für Uptime Kuma Push-Heartbeats |
| `<NON_ROOT_USER>` | Lokaler Nicht-Root System-Benutzer |

---
