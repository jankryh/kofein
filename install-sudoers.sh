#!/bin/bash
# install-sudoers.sh — lets Kofein toggle closed-lid mode (pmset disablesleep) without a password prompt.
# The rule is narrow: only `/usr/bin/pmset -a disablesleep 0|1`, only for the current user.
#
#   Install:    sudo ./install-sudoers.sh
#   Uninstall:  sudo rm /etc/sudoers.d/kofein
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo: sudo $0"; exit 1; }
USER_NAME="${SUDO_USER:-$(stat -f %Su /dev/console)}"
TMP="$(mktemp)"
cat > "$TMP" <<EOF
# Kofein: toggle closed-lid mode without a password
$USER_NAME ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
EOF
visudo -cf "$TMP" >/dev/null
install -m 0440 -o root -g wheel "$TMP" /etc/sudoers.d/kofein
rm -f "$TMP"
echo "OK: /etc/sudoers.d/kofein installed for user $USER_NAME"
