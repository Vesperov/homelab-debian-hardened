# Self-Hosted Debian Home Server & Hardened Infrastructure

Ein praxisnahes Homelab-Projekt auf Basis von **Debian 13 (Trixie)**, **Docker/Podman**, **Tailscale** und **systemd**, entwickelt zur Demonstration lokaler Systemadministration, Container-Sicherheit und automatisierter Pipelines für die Bewerbung als *Fachinformatiker für Systemintegration*.

## 📋 Repository-Struktur
* `docs/`: Architektur-Dokumentation & Troubleshooting-Logs
* `docker/`: Docker Compose Stacks (127.0.0.1 Localhost-Binding)
* `systemd/`: Path & Service Automation Units
* `scripts/`: System-Härtung & Socket-Verifikation (`ss -tlnp`)
