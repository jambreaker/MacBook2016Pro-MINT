#!/usr/bin/env bash
# ============================================================================
# install.sh — Audio driver installer for MacBookPro13,2 (CS8409/Cirrus Logic)
#
# Installs the snd_hda_macbookpro DKMS module (patched for Linux Mint),
# configures PipeWire routing, sets up ALSA mixer levels, and optionally
# installs a post-reboot health-check script.
#
# Usage:  sudo ./install.sh
# ============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KVER="$(uname -r)"
REPO_URL="https://github.com/davidjo/snd_hda_macbookpro.git"
CLONE_DIR="/tmp/snd_hda_macbookpro"
DKMS_NAME="snd_hda_macbookpro"
DKMS_VER="0.1"
# Persistent source directory — survives /tmp cleanup and reboots
DKMS_SRC_DIR="/usr/src/${DKMS_NAME}-${DKMS_VER}"

# Fallback sink/source names (auto-detected at runtime)
FALLBACK_SINK="alsa_output.pci-0000_00_1f.3.analog-stereo"
FALLBACK_SOURCE="alsa_input.pci-0000_00_1f.3.analog-stereo"

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
info()  { echo -e "\033[1;34m[INFO]\033[0m  $*"; }
ok()    { echo -e "\033[1;32m[OK]\033[0m    $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m  $*"; }
error() { echo -e "\033[1;31m[ERROR]\033[0m $*"; }

# Run a command as the real (non-root) user — needed for PipeWire / PulseAudio
run_as_user() {
    if [[ -n "${SUDO_USER:-}" ]]; then
        local uid
        uid="$(id -u "$SUDO_USER")"
        sudo -u "$SUDO_USER" XDG_RUNTIME_DIR="/run/user/${uid}" "$@"
    else
        "$@"
    fi
}

# ---------------------------------------------------------------------------
# Pre-flight checks
# ---------------------------------------------------------------------------
if [[ $EUID -ne 0 ]]; then
    error "This script must be run as root:"
    echo  "  sudo $0"
    exit 1
fi

echo ""
echo "=============================================="
echo "  CS8409 Audio driver installer"
echo "  (MacBookPro13,2 — Cirrus Logic CS8409)"
echo "=============================================="
echo "  Kernel : ${KVER}"
echo "  Source : ${SCRIPT_DIR}"
echo "=============================================="
echo ""

# ---------------------------------------------------------------------------
# Step 1 — Dependencies
# ---------------------------------------------------------------------------
info "[1/8] Checking build dependencies ..."

DEPS=(dkms build-essential "linux-headers-${KVER}" git)
MISSING=()
for pkg in "${DEPS[@]}"; do
    if ! dpkg -s "$pkg" &>/dev/null; then
        MISSING+=("$pkg")
    fi
done

if [[ ${#MISSING[@]} -gt 0 ]]; then
    info "Installing missing packages: ${MISSING[*]}"
    apt-get update -qq
    apt-get install -y "${MISSING[@]}"
fi
ok "Build dependencies satisfied."

# ---------------------------------------------------------------------------
# Step 2 — Clone snd_hda_macbookpro repository
# ---------------------------------------------------------------------------
info "[2/8] Cloning snd_hda_macbookpro repository ..."

if [[ -d "${CLONE_DIR}" ]]; then
    info "Removing previous clone at ${CLONE_DIR}"
    rm -rf "${CLONE_DIR}"
fi

git clone --depth 1 "${REPO_URL}" "${CLONE_DIR}"
ok "Repository cloned to ${CLONE_DIR}"

# ---------------------------------------------------------------------------
# Step 3 — Patch for Linux Mint (bypass Ubuntu source download)
# ---------------------------------------------------------------------------
info "[3/8] Patching install script for Linux Mint ..."

cd "${CLONE_DIR}"

# Linux Mint does not ship matching linux-source-* packages.
# The upstream install.cirrus.driver.sh detects Ubuntu and tries to fetch
# kernel sources via apt.  Setting isubuntu=0 forces the kernel.org path.
cp install.cirrus.driver.sh install.cirrus.driver.no-ubuntu-source.sh
# Force all distro checks to stay on the non-Ubuntu path.
# Upstream sets isubuntu=1 in multiple branches, so replacing each assignment
# is more robust than changing a single conditional line.
sed -i 's/isubuntu=1/isubuntu=0/g' install.cirrus.driver.no-ubuntu-source.sh
sed -i 's/isubuntu=1/isubuntu=0/g' install.cirrus.driver.pre617.sh
chmod +x install.cirrus.driver.no-ubuntu-source.sh
ok "Created patched install.cirrus.driver.no-ubuntu-source.sh (isubuntu=0)"

# Update dkms.conf PRE_BUILD to use the patched script
if grep -q 'install.cirrus.driver.sh' dkms.conf; then
    sed -i 's|install\.cirrus\.driver\.sh|install.cirrus.driver.no-ubuntu-source.sh|g' dkms.conf
    ok "dkms.conf PRE_BUILD updated to use patched script"
else
    warn "dkms.conf does not reference install.cirrus.driver.sh — skipping patch"
fi

# Kernel >= 6.17 restructured the HDA tree: module lands in codecs/cirrus/
KVER_MAJOR="$(echo "${KVER}" | cut -d. -f1)"
KVER_MINOR="$(echo "${KVER}" | cut -d. -f2)"
if [[ "${KVER_MAJOR}" -gt 6 ]] || { [[ "${KVER_MAJOR}" -eq 6 ]] && [[ "${KVER_MINOR}" -ge 17 ]]; }; then
    sed -i 's|BUILT_MODULE_LOCATION\[0\]="build/hda"|BUILT_MODULE_LOCATION[0]="build/hda/codecs/cirrus"|g' dkms.conf
    ok "dkms.conf BUILT_MODULE_LOCATION patched for kernel >= 6.17 (codecs/cirrus/)"
fi

# Copy patched source to a persistent location so that dkms.conf is
# accessible after /tmp is cleaned (e.g. on reboot or by systemd-tmpfiles).
info "Copying patched source to ${DKMS_SRC_DIR} ..."
rm -rf "${DKMS_SRC_DIR}"
cp -r "${CLONE_DIR}/" "${DKMS_SRC_DIR}"
cd "${DKMS_SRC_DIR}"
ok "Patched source copied to ${DKMS_SRC_DIR}"

# ---------------------------------------------------------------------------
# Step 4 — DKMS build & install
# ---------------------------------------------------------------------------
info "[4/8] Building and installing DKMS module ..."

# Remove previous registration (idempotent — ignore errors)
# The -r flag in dkms.sh tries rm -f on src_dir; since it is now a real
# directory (not a symlink) that rm -f is harmless, dkms remove handles it.
dkms remove -m "${DKMS_NAME}" -v "${DKMS_VER}" --all 2>/dev/null || true
rm -f /usr/src/${DKMS_NAME}-${DKMS_VER} 2>/dev/null || true  # remove old symlink if any
[[ -e "${DKMS_SRC_DIR}" ]] || cp -r "${CLONE_DIR}/" "${DKMS_SRC_DIR}"

# Build and install from the persistent source directory
bash "${DKMS_SRC_DIR}/dkms.sh"

DKMS_KERNEL_STATUS="$(dkms status -m "${DKMS_NAME}" -v "${DKMS_VER}" -k "${KVER}" 2>/dev/null || true)"
DKMS_KO_FILE="/lib/modules/${KVER}/updates/dkms/snd-hda-codec-cs8409.ko.zst"
if [[ "${DKMS_KERNEL_STATUS}" != *"installed"* && ! -f "${DKMS_KO_FILE}" ]]; then
    error "DKMS install did not succeed for kernel ${KVER}."
    warn "dkms status output: ${DKMS_KERNEL_STATUS:-<empty>}"
    warn "See build log: /var/lib/dkms/${DKMS_NAME}/${DKMS_VER}/build/make.log"
    exit 1
fi

ok "DKMS module ${DKMS_NAME}/${DKMS_VER} installed for kernel ${KVER}"

# ---------------------------------------------------------------------------
# Step 5 — Restart PipeWire audio stack
# ---------------------------------------------------------------------------
info "[5/8] Restarting PipeWire audio stack ..."

if run_as_user systemctl --user is-active pipewire &>/dev/null; then
    run_as_user systemctl --user restart wireplumber pipewire pipewire-pulse
    ok "PipeWire / WirePlumber / PipeWire-Pulse restarted."
else
    warn "PipeWire not active — skipping restart (will be active after reboot)."
fi

# Give PipeWire a moment to settle
sleep 2

# ---------------------------------------------------------------------------
# Step 6 — Configure audio output & microphone
# ---------------------------------------------------------------------------
info "[6/8] Configuring audio output and microphone ..."

PIPEWIRE_SINK_CONFIGURED=0
PIPEWIRE_SOURCE_CONFIGURED=0

# --- Auto-detect sink (analog output) ---
SINK="${FALLBACK_SINK}"
DETECTED_SINK="$(run_as_user pactl list short sinks 2>/dev/null \
    | grep -i 'analog' | awk '{print $2}' | head -n 1 || true)"
if [[ -n "${DETECTED_SINK}" ]]; then
    SINK="${DETECTED_SINK}"
    ok "Auto-detected sink: ${SINK}"
elif [[ -n "${SINK}" ]]; then
    warn "Could not auto-detect sink — using fallback: ${SINK}"
else
    warn "Could not auto-detect sink and no fallback defined."
fi

if [[ -n "${SINK}" ]] && run_as_user pactl set-default-sink "${SINK}" 2>/dev/null; then
    run_as_user pactl set-sink-mute @DEFAULT_SINK@ 0 || warn "Could not unmute default sink"
    run_as_user pactl set-sink-volume @DEFAULT_SINK@ 100% || warn "Could not set default sink volume"
    PIPEWIRE_SINK_CONFIGURED=1
    ok "Output: default sink set, unmuted, volume 100%"
else
    warn "Skipping sink configuration (sink unavailable in current PipeWire session)."
fi

# --- Auto-detect source (analog input, excluding monitor) ---
SOURCE="${FALLBACK_SOURCE}"
DETECTED_SOURCE="$(run_as_user pactl list short sources 2>/dev/null \
    | grep -iv 'monitor' | grep -i 'analog' | awk '{print $2}' | head -n 1 || true)"
if [[ -n "${DETECTED_SOURCE}" ]]; then
    SOURCE="${DETECTED_SOURCE}"
    ok "Auto-detected source: ${SOURCE}"
elif [[ -n "${SOURCE}" ]]; then
    warn "Could not auto-detect source — using fallback: ${SOURCE}"
else
    warn "Could not auto-detect source and no fallback defined."
fi

if [[ -n "${SOURCE}" ]] && run_as_user pactl set-default-source "${SOURCE}" 2>/dev/null; then
    run_as_user pactl set-source-mute @DEFAULT_SOURCE@ 0 || warn "Could not unmute default source"
    run_as_user pactl set-source-volume @DEFAULT_SOURCE@ 100% || warn "Could not set default source volume"
    PIPEWIRE_SOURCE_CONFIGURED=1
    ok "Input: default source set, unmuted, volume 100%"
else
    warn "Skipping source configuration (source unavailable in current PipeWire session)."
fi

# --- ALSA mixer: Internal Mic ---
amixer -c 0 set 'Internal Mic' 80% cap   2>/dev/null || warn "'Internal Mic' mixer control not found"
amixer -c 0 set 'Internal Mic Boost' 50%  2>/dev/null || warn "'Internal Mic Boost' mixer control not found"
ok "ALSA mixer: Internal Mic 80%, Boost 50%, capture enabled"

# Persist ALSA mixer settings so they survive reboot
if command -v alsactl &>/dev/null; then
    alsactl store 2>/dev/null || warn "alsactl store failed — mixer settings may not persist after reboot"
    ok "ALSA mixer settings saved (alsactl store)"
fi

# ---------------------------------------------------------------------------
# Step 7 — Optional: Post-reboot audio health-check script
# ---------------------------------------------------------------------------
echo ""
info "[7/8] Post-reboot audio health-check script (optional)"
echo ""
echo "  Installs a quick-check script to /usr/local/sbin/audio-check.sh"
echo "  that verifies DKMS status, loaded modules, sinks, sources,"
echo "  and runs a short speaker + microphone test."
echo ""

INSTALL_CHECK="n"
read -r -p "  Install audio health-check script? [y/N] " INSTALL_CHECK </dev/tty || INSTALL_CHECK="n"

if [[ "${INSTALL_CHECK,,}" == "y" ]]; then
    SCRIPTS_SRC="${SCRIPT_DIR}/scripts"
    if [[ -f "${SCRIPTS_SRC}/audio-check.sh" ]]; then
        install -m 0755 "${SCRIPTS_SRC}/audio-check.sh" /usr/local/sbin/audio-check.sh
        ok "Health-check script → /usr/local/sbin/audio-check.sh"
        echo "  Run after reboot:  audio-check.sh"
    else
        warn "scripts/audio-check.sh not found in ${SCRIPTS_SRC} — skipping."
    fi
else
    info "Skipped health-check script installation."
fi

# ---------------------------------------------------------------------------
# Step 8 — Verification
# ---------------------------------------------------------------------------
echo ""
info "[8/8] Running verification checks ..."
echo ""

CHECKS_PASSED=0
CHECKS_TOTAL=0

run_check() {
    local label="$1"
    shift
    CHECKS_TOTAL=$((CHECKS_TOTAL + 1))
    local output
    if output=$("$@" 2>&1) && [[ -n "$output" ]]; then
        ok "${label}"
        echo "      ${output}" | head -n 5
        CHECKS_PASSED=$((CHECKS_PASSED + 1))
    else
        warn "${label} — FAILED or empty"
    fi
}

check_dkms_installed() {
    dkms status | grep "${DKMS_NAME}"
}

check_kernel_module_loaded() {
    lsmod | grep snd_hda_codec_cs8409
}

check_playback_device() {
    aplay -l 2>/dev/null | grep -i 'CS8409\|Analog'
}

check_capture_device() {
    arecord -l 2>/dev/null | grep -i 'CS8409\|Analog'
}

check_pipewire_sink() {
    run_as_user pactl list short sinks 2>/dev/null | grep -i analog
}

check_pipewire_source() {
    run_as_user pactl list short sources 2>/dev/null | grep -iv monitor | grep -i analog
}

run_check "DKMS module installed" \
    check_dkms_installed

run_check "Kernel module loaded (snd_hda_codec_cs8409)" \
    check_kernel_module_loaded

run_check "Playback device available (aplay)" \
    check_playback_device

run_check "Capture device available (arecord)" \
    check_capture_device

run_check "PipeWire sink available" \
    check_pipewire_sink

run_check "PipeWire source available" \
    check_pipewire_source

echo ""
if [[ ${CHECKS_PASSED} -eq ${CHECKS_TOTAL} ]]; then
    ok "All ${CHECKS_TOTAL}/${CHECKS_TOTAL} checks passed."
else
    warn "${CHECKS_PASSED}/${CHECKS_TOTAL} checks passed. Some may require a reboot."
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo ""
echo "=============================================="
echo "  Installation complete"
echo "=============================================="
echo ""
echo "  Installed components:"
echo "    • snd_hda_macbookpro DKMS module (CS8409/Cirrus Logic audio codec)"
if [[ ${PIPEWIRE_SINK_CONFIGURED} -eq 1 || ${PIPEWIRE_SOURCE_CONFIGURED} -eq 1 ]]; then
echo "    • PipeWire routing configured (available default sink/source set)"
else
echo "    • PipeWire routing skipped (no usable sink/source detected in current session)"
fi
echo "    • ALSA mixer levels set (Internal Mic 80%, Boost 50%)"
if [[ "${INSTALL_CHECK,,}" == "y" ]]; then
echo "    • Post-reboot health-check script (/usr/local/sbin/audio-check.sh)"
fi
echo ""
echo "  A reboot is recommended to fully activate the driver:"
echo "    sudo reboot"
echo ""
echo "  Quick checks after reboot:"
echo "    dkms status | grep snd_hda_macbookpro"
echo "    lsmod | grep snd_hda_codec_cs8409"
echo "    speaker-test -D default -c 2 -t sine -f 440 -l 1"
if [[ "${INSTALL_CHECK,,}" == "y" ]]; then
echo "    audio-check.sh   # full health-check"
fi
echo ""
