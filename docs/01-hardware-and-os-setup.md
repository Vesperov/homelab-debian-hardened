# Hardware-Spezifikation, BIOS-Konfiguration & USB-lose OS-Installation (Debian 13 Trixie)

Diese Dokumentation beschreibt die physische Evaluierung, die Firmware-Konfiguration sowie die vollständige Betriebssystem-Installation von **Debian 13 (Trixie)** auf einem ausgemusterten Notebook zur Verwendung als gehärteter, energieeffizienter 24/7-Homelab-Server (`lab`). 

Besondere Priorität hatte die schlüssellose Erstinstallation ohne physisches USB-Installationsmedium (via **Grub2Win**), die Systemd-Energiesteuerung für den Dauerbetrieb bei geschlossenem Laptop-Deckel sowie die Einrichtung von KVM-Virtualisierungsschnittstellen.

---

## 1. Hardware-Spezifikation & BIOS-Virtualisierung

### 1.1 Evaluierung der Host-Hardware
Als Server-Hardware dient ein Lenovo IdeaPad Notebook mit geringer Leistungsaufnahme und dedizierter Hardware-Virtualisierung:

* **Prozessor (CPU):** Intel Core i5-7200U (7th Gen Kaby Lake)
  * **Kerne / Threads:** 2 Physische Kerne / 4 Logische Threads
  * **Taktrate:** 2.50 GHz Basis, bis zu 3.10 GHz Turbo Boost
  * **TDP:** 15W (Leerlauf-Leistungsaufnahme typischerweise zwischen 6–12W, ideal für 24/7-Betrieb)
  * **Virtualisierungs-Features:** Hardwaregestützte Virtualisierung (**Intel VT-x**), Extended Page Tables (**EPT**), Directed I/O (**VT-d**) sowie **VMCS Shadowing** für verschachtelte Virtualisierung (Nested Virtualization).
  * **Architektur:** 64-Bit x86 (`amd64` in der Debian-Paketnomenklatur).
* **Arbeitsspeicher (RAM):** 8 GB DDR4 (7.90 GB adressierbar). Ausreichend für systemd, Docker-Container und Podman-Sandboxes.
* **Netzwerkschnittstellen:**
  * Ethernet-Adapter (`enp3s0`): Primäre Verbindung für SSH, Docker-Bridges und Servicedienste.
  * Wi-Fi-Modul (`wlp2s0`): Sekundäre Schnittstelle, bei der Aufstellung als Headless-Server deaktiviert bzw. isoliert.

---

### 1.2 Firmware-Konfiguration (BIOS / UEFI)
Vor der Betriebssystem-Installation wurden grundlegende Firmware-Einstellungen angepasst:

1. **Aufrufen des BIOS:** Betätigen der recessed **Novo-Taste** (Pinhole-Button an der Gehäuseseite) im ausgeschalteten Zustand und Auswahl von **BIOS Setup** (alternativ Tastenkombination `Fn + F2` beim Systemstart).
2. **Aktivierung der Virtualisierung:**
   * Navigieren zum Reiter **Configuration** / **Security**.
   * Aktivieren von **Intel Virtual Technology** (`Enabled`).
   * Aktivieren von **Intel VT-d** (`Enabled`) zur direkten E/A-Gerätedurchreichung.
3. **Secure Boot & Boot-Order:**
   * Deaktivierung bzw. Anpassung von Secure Boot zur Vermeidung von Signaturkonflikten mit spezifischen Kernel-Modulen.
   * Speichern und Neustarten mittels `F10`.

---

## 2. Systemd Power Management & 24/7-Server-Anpassungen

Um das Laptop dauerhaft geschlossen und netzbetrieben als Headless-Server betreiben zu können, ohne dass systemd beim Schließen des Displays in den Standby-Modus schaltet, wurden systemd-Logind-Overrides definiert.

### 2.1 Konfiguration von `logind.conf`
Bearbeiten der Datei `/etc/systemd/logind.conf`:

```ini
[Login]
# Verhindert Standby/Suspend beim Schließen des Laptop-Deckels
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
LidSwitchIgnoreInhibited=no
```

Übernahme der Einstellungen ohne Systemneustart:
```bash
sudo systemctl restart systemd-logind
```

### 2.2 Akku-Schonung im Dauerbetrieb
Zur Vermeidung von Akkuschwellungen bei dauerhafter 24/7-Stromversorgung über das Netzteil wird die Lade-Obergrenze des Lithium-Ionen-Akkus via `tlp` auf 60–80 % begrenzt:
```bash
sudo apt update && sudo apt install -y tlp
```
Alternativ wird der Schwellenwert direkt im Sysfs angepasst:
```bash
echo 60 | sudo tee /sys/class/power_supply/BAT0/charge_control_end_threshold
```

---

## 3. USB-lose Debian 13 (Trixie) Installation via Grub2Win

Mangels eines physischen USB-Sticks wurde der Debian-Installer direkt aus dem laufenden Windows-System in den Arbeitsspeicher (`toram`) geladen.

### 3.1 Vorbereitung unter Windows
1. **ISO-Bereitstellung:** Download des offiziellen **Debian 13 (Trixie) Netinst AMD64 ISO** und Ablegen der Datei direkt im Stammverzeichnis als `C:\debian.iso`.
2. **Deaktivierung von Fast Startup:** Verhindert das Sperren des NTFS-Dateisystems durch den Windows-Schnellstart:
   ```cmd
   powercfg /h off
   ```

---

### 3.2 Bootloader-Integration in Grub2Win
Über das Tool **Grub2Win** wurde in der Datei `C:\grub2\userfiles\usersection.cfg` ein benutzerdefinierter Boot-Eintrag angelegt:

```grub
menuentry "Debian 13 Netinst Installer (RAM)" {
    savedefault
    search --set=root --file /debian.iso
    loopback loop /debian.iso
    linux (loop)/install.amd/vmlinuz toram iso-scan/filename=/debian.iso --- quiet
    initrd (loop)/install.amd/initrd.gz
}
```

* **Funktionsweise des `toram`-Parameters:** Lädt das komplette Installer-Image in den Arbeitsspeicher (RAM). Dadurch wird die Festplatte während des Bootvorgangs vollständig unmounted, sodass der Installer im späteren Verlauf die gesamte Festplatte inkl. der Windows-Partitionen und des temporären ISOs löschen kann.

---

## 4. Bootloader- & Kernel-Troubleshooting Log

Während der USB-losen Erstinstallation traten spezifische technische Hindernisse auf, die systematisch analysiert und gelöst wurden:

### 4.1 Fehler 1: Kernel Panic (`unknown-block(0,0)`) & NTFS-Mounting
* **Symptom:** Der Bootvorgang brach ab mit der Fehlermeldung `VFS: Unable to mount root fs on unknown-block(0,0)`.
* **Ursache:** Das Standard-Initrd des Netinst-ISOs konnte die `debian.iso`-Datei auf der NTFS-Partition nicht finden, da das NTFS-Dateisystem unsauber heruntergefahren oder durch Windows Fast Startup schreibgeschützt war.
* **Lösung:** Ausführen von `powercfg /h off` in Windows, Überprüfung auf korrekte Dateiendungen (Vermeidung von `debian.iso.iso`) und Ausführen eines sauberen Reboots über `shutdown /r /fw /t 0`.

### 4.2 Fehler 2: Tastatur-Mapping bei AZERTY-Layout in GRUB
* **Symptom:** Bei der Eingabe von Boot-Befehlen in der GRUB-Kommandozeile wurden Zeichen wie `/`, `=` oder `-` falsch interpretiert.
* **Ursache:** Die GRUB-Shell verwendet standardmäßig das US-QWERTY-Layout, während die physische Tastatur ein französisches AZERTY-Layout besaß.
* **Zuordnungs-Matrix für GRUB:**
  * Taste `=` liegt auf der AZERTY-Taste `=` (neben der Rücktaste).
  * Taste `/` liegt auf der AZERTY-Taste `!` / `:`.
  * Taste `-` liegt auf der AZERTY-Taste `)` / °.

---

### 4.3 Notfall-Prozedur: Passwort-Reset via GRUB Single-User Mode
Falls das Benutzer- oder Root-Passwort nach der Installation zurückgesetzt werden muss (ohne Live-USB):

1. **GRUB-Menü aufrufen:** Während des Bootvorgangs `Esc` gedrückt halten.
2. **Boot-Eintrag editieren:** Den Haupt-Eintrag *Debian GNU/Linux* markieren und `e` drücken.
3. **Kernel-Zeile anpassen:** Am Ende der Zeile `linux /boot/vmlinuz-...` den Parameter anfügen:
   ```text
   rw init=/bin/bash
   ```
4. **Booten:** `Ctrl + X` oder `F10` drücken, um direkt in eine Root-Shell (`root@(none):/#`) zu starten.
5. **Passwort zurücksetzen & Benutzerrechte vergeben:**
   ```bash
   mount -o remount,rw /
   passwd studis
   passwd root
   usermod -aG sudo studis
   sync
   exec /sbin/init
   ```

---

## 5. System-Erstkonfiguration & Headless-Bereitstellung

### 5.1 Minimal-Installation (Softwareauswahl)
Bei der Softwareauswahl im Debian-Installer wurden sämtliche grafischen Desktop-Umgebungen (GNOME, KDE etc.) abgewählt, um Systemressourcen zu schonen. Es wurden exklusiv installiert:
* **SSH Server** (für den Remote-Zugriff via OpenSSH)
* **Standard System Utilities** (Basis-Tools)

---

### 5.2 Verifikation der KVM-Virtualisierung & Nested Virtualization
Nach dem ersten Booten in das Headless-Debian wurde die Hardware-Virtualisierung im Linux-Kernel geprüft:

```bash
# 1. Prüfen, ob VT-x auf allen 4 CPU-Threads aktiv ist (Erwarteter Output: 4)
egrep -c '(vmx|svm)' /proc/cpuinfo

# 2. Prüfen des KVM-Intel Kernel-Moduls
cat /sys/module/kvm_intel/parameters/nested

# 3. Permanentes Aktivieren von Nested Virtualization
echo "options kvm_intel nested=1" | sudo tee /etc/modprobe.d/kvm-intel.conf
sudo modprobe -r kvm_intel
sudo modprobe kvm_intel
```

Verifikation: Das Kernel-Modul meldet `Y` bzw. `1` auf `/sys/module/kvm_intel/parameters/nested`.

