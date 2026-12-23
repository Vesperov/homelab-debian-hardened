#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m'

echo "=========================================================================="
echo "          HOMELAB KERNEL SOCKET SECURITY AUDIT (ss -tlnp)               "
echo "=========================================================================="
echo ""
echo "[+] Currently Listening TCP Sockets:"
ss -tlnp | awk 'NR==1 || /LISTEN/'
echo ""

UNSAFE_SOCKETS=$(ss -tlnp | grep '0.0.0.0:' | grep -v ':22 ' || true)

if [ -n "$UNSAFE_SOCKETS" ]; then
    echo -e "${RED}[!] WARNING: Found services listening on ALL interfaces (0.0.0.0):${NC}"
    echo "$UNSAFE_SOCKETS"
    echo -e "${RED}[!] Action required: Rebind these services strictly to 127.0.0.1!${NC}"
else
    echo -e "${GREEN}[✔] SUCCESS: No unauthorized non-SSH services bound to 0.0.0.0 wildcard.${NC}"
fi

echo ""
echo "[+] Verified Localhost (127.0.0.1) Loopback Services:"
ss -tlnp | grep '127.0.0.1:' || echo "No 127.0.0.1 services detected."
echo "=========================================================================="
