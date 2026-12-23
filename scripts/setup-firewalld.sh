#!/usr/bin/env bash
set -euo pipefail

echo "[+] Starting firewalld hardening procedure..."
sudo systemctl enable --now firewalld
sudo firewall-cmd --set-default-zone=drop
sudo firewall-cmd --permanent --zone=trusted --add-interface=tailscale0
sudo firewall-cmd --permanent --zone=trusted --add-service=ssh
sudo firewall-cmd --reload
sudo firewall-cmd --get-active-zones
echo "[✔] Firewalld hardening completed successfully."
