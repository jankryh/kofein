#!/bin/bash
# install-sudoers.sh — jednorázově povolí Kofeinu přepínat `pmset disablesleep` bez hesla.
# Pravidlo je úzké: jen /usr/bin/pmset -a disablesleep 0|1 pro aktuálního uživatele.
# Spusť ručně v Terminálu:  sudo ~/Projects/Kofein/install-sudoers.sh
# Odinstalace:              sudo rm /etc/sudoers.d/kofein
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Spusť přes sudo: sudo $0"; exit 1; }
USER_NAME="${SUDO_USER:-$(stat -f %Su /dev/console)}"
TMP="$(mktemp)"
cat > "$TMP" <<EOF
# Kofein: přepínání režimu "zavřené víko" bez hesla
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
EOF
visudo -cf "$TMP" >/dev/null
install -m 0440 -o root -g wheel "$TMP" /etc/sudoers.d/kofein
rm -f "$TMP"
echo "OK: /etc/sudoers.d/kofein (uživatel $USER_NAME)"
