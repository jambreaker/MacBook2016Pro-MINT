#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_FILE="$SCRIPT_DIR/brcmfmac43602-pcie.txt"
DEST_DIR="/lib/firmware/brcm"
DEST_GENERIC="$DEST_DIR/brcmfmac43602-pcie.txt"

info() { echo "[INFO]  $*"; }
ok()   { echo "[OK]    $*"; }
warn() { echo "[WARN]  $*"; }

is_live_session() {
  [[ -e /run/live/medium ]] || grep -qsE '(boot=casper|boot=live)' /proc/cmdline
}

backup_if_exists() {
  local target="$1"
  if [[ -f "$target" ]]; then
    local ts
    ts="$(date +%Y%m%d-%H%M%S)"
    cp -a "$target" "${target}.bak-${ts}"
    info "Backup created: ${target}.bak-${ts}"
  fi
}

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  echo "Please run as root, e.g.: sudo ./install.sh"
  exit 1
fi

if [[ ! -f "$SRC_FILE" ]]; then
  echo "Source not found: $SRC_FILE"
  exit 1
fi

echo ""
echo "=============================================="
echo "  Broadcom BCM43602 WLAN NVRAM Installer"
echo "=============================================="
echo "  Quelle: $SRC_FILE"
echo "  Ziel  : $DEST_DIR"
echo "=============================================="
echo ""

if is_live_session; then
  warn "Live session detected. Without persistence, this change is lost after reboot."
fi

info "[1/4] Preparing firmware directory ..."
mkdir -p "$DEST_DIR"

info "[2/4] Installing firmware files ..."
backup_if_exists "$DEST_GENERIC"
install -m 0644 "$SRC_FILE" "$DEST_GENERIC"
ok "Installed: $DEST_GENERIC"

if [[ -r /sys/class/dmi/id/sys_vendor && -r /sys/class/dmi/id/product_name ]]; then
  sys_vendor="$(tr -d '\n' < /sys/class/dmi/id/sys_vendor)"
  product_name="$(tr -d '\n' < /sys/class/dmi/id/product_name)"

  if [[ -n "$sys_vendor" && -n "$product_name" ]]; then
    dest_dmi="$DEST_DIR/brcmfmac43602-pcie.${sys_vendor}-${product_name}.txt"
    backup_if_exists "$dest_dmi"
    install -m 0644 "$SRC_FILE" "$dest_dmi"
    ok "Installed: $dest_dmi"
  fi
fi

info "[3/4] Activating change without reboot ..."
echo ""

if command -v nmcli >/dev/null 2>&1; then
  nmcli radio wifi off || true
fi

if command -v systemctl >/dev/null 2>&1; then
  systemctl stop NetworkManager 2>/dev/null || true
  systemctl stop wpa_supplicant 2>/dev/null || true
fi

for iface in /sys/class/net/wl*; do
  [[ -e "$iface" ]] || continue
  ip link set "$(basename "$iface")" down 2>/dev/null || true
done

reloaded=0
if modprobe -r brcmfmac brcmutil cfg80211 2>/dev/null; then
  if modprobe cfg80211 && modprobe brcmutil && modprobe brcmfmac; then
    reloaded=1
  else
    warn "brcmfmac could not be reloaded after unloading."
  fi
else
  warn "Wi-Fi modules could not be unloaded cleanly (in use)."
  warn "The new file is installed; trying to continue without a full reload."
  modprobe brcmfmac || true
fi

if command -v systemctl >/dev/null 2>&1; then
  systemctl start wpa_supplicant 2>/dev/null || true
  systemctl start NetworkManager 2>/dev/null || true
fi

if command -v nmcli >/dev/null 2>&1; then
  nmcli radio wifi on || true
fi

if [[ "$reloaded" -eq 1 ]]; then
  ok "Driver reloaded."
else
  warn "Driver reload was incomplete. A reboot is strongly recommended in this case."
fi

info "[4/4] Quick verification ..."
if lsmod | grep -Eq '^brcmfmac([[:space:]]|$)'; then
  ok "Kernel module brcmfmac is loaded."
else
  warn "Kernel module brcmfmac does not appear to be loaded."
fi

if command -v nmcli >/dev/null 2>&1; then
  nmcli --terse --fields DEVICE,TYPE,STATE device status | grep ':wifi:' || \
    warn "No Wi-Fi device found via nmcli."
fi

if command -v dmesg >/dev/null 2>&1; then
  info "Latest brcmfmac messages (for troubleshooting):"
  dmesg | grep -Ei 'brcmfmac|brcm|cfg80211' | tail -n 12 || true
fi

echo ""
echo "Done."
echo "A system reboot is still recommended afterwards."
