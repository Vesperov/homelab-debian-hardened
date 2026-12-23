#!/usr/bin/env bash
set -euo pipefail

LOCKFILE="/tmp/dangerzone-process.lock"
INBOX_DIR="/home/studis/syncthing/inbox"
OUTBOX_DIR="/home/studis/syncthing/outbox"
PUSH_URL_FILE="/etc/dangerzone/uptime-kuma-push.url"

exec 200>"$LOCKFILE"
flock -n 200 || { echo "[!] Processing already in progress. Exiting."; exit 0; }

echo "[+] Starting Dangerzone document sanitization sweep..."
mkdir -p "$INBOX_DIR" "$OUTBOX_DIR"

find "$INBOX_DIR" -maxdepth 1 -type f \\( -name "*.pdf" -o -name "*.docx" -o -name "*.doc" -o -name "*.png" -o -name "*.jpg" \\) | while read -r FILE; do
    if [[ "$FILE" == *".syncthing."* ]] || [[ "$FILE" == *"~syncthing~"* ]]; then
        continue
    fi
    if fuser "$FILE" >/dev/null 2>&1; then
        echo "[*] File $FILE is still being written by Syncthing. Skipping..."
        continue
    fi

    FILENAME=$(basename "$FILE")
    SAFE_PDF_NAME="${FILENAME%.*}-safe.pdf"
    
    echo "[+] Sanitizing untrusted document: $FILENAME -> $SAFE_PDF_NAME"

    if /usr/local/bin/podman-dangerzone --no-gui "$FILE" --output-filename "$OUTBOX_DIR/$SAFE_PDF_NAME"; then
        echo "[✔] Sanitized successfully: $SAFE_PDF_NAME"
        rm -f "$FILE"
        if [ -f "$PUSH_URL_FILE" ]; then
            PUSH_URL=$(cat "$PUSH_URL_FILE")
            curl -s "$PUSH_URL?status=up&msg=Sanitized+$SAFE_PDF_NAME" >/dev/null || true
        fi
    else
        echo "[!] ERROR: Failed to sanitize $FILENAME"
        if [ -f "$PUSH_URL_FILE" ]; then
            PUSH_URL=$(cat "$PUSH_URL_FILE")
            curl -s "$PUSH_URL?status=down&msg=Sanitization+failed+$FILENAME" >/dev/null || true
        fi
    fi
done
echo "[+] Dangerzone sweep completed."
