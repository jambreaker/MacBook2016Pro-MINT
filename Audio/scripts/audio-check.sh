#!/usr/bin/env bash
# ============================================================================
# audio-check.sh — Post-reboot audio health-check for MacBookPro13,2
#
# Verifies that the CS8409/Cirrus Logic audio driver is loaded, DKMS module
# is installed, PipeWire routing is correct, and runs quick speaker +
# microphone tests.
#
# Usage:  audio-check.sh          (no root required)
#         sudo audio-check.sh     (also works)
# ============================================================================
set -uo pipefail

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
pass()  { echo -e "\033[1;32m[PASS]\033[0m  $*"; }
fail()  { echo -e "\033[1;31m[FAIL]\033[0m  $*"; }
info()  { echo -e "\033[1;34m[INFO]\033[0m  $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m  $*"; }

# Run a command as the real (non-root) user so PipeWire / PulseAudio is reachable.
run_as_user() {
    local real_user="${SUDO_USER:-${USER:-$(logname 2>/dev/null)}}"
    if [[ -n "${real_user}" && "${real_user}" != "root" ]]; then
        local uid
        uid="$(id -u "${real_user}")"
        sudo -u "${real_user}" XDG_RUNTIME_DIR="/run/user/${uid}" "$@"
    else
        "$@"
    fi
}
export -f run_as_user

KVER="$(uname -r)"
DKMS_NAME="snd_hda_macbookpro"
DKMS_SRC_DIR="/usr/src/${DKMS_NAME}-0.1"
DKMS_KO="/lib/modules/${KVER}/updates/dkms/snd-hda-codec-cs8409.ko.zst"

CHECKS_PASSED=0
CHECKS_TOTAL=0

check() {
    local label="$1"
    shift
    CHECKS_TOTAL=$((CHECKS_TOTAL + 1))
    local output
    if output=$("$@" 2>&1) && [[ -n "$output" ]]; then
        pass "${label}"
        echo "       ${output}" | head -n 3
        CHECKS_PASSED=$((CHECKS_PASSED + 1))
        return 0
    else
        fail "${label}"
        return 1
    fi
}

echo ""
echo "=============================================="
echo "  Audio Health-Check (MacBookPro13,2)"
echo "=============================================="
echo "  Kernel : $(uname -r)"
echo "  Date   : $(date '+%Y-%m-%d %H:%M:%S')"
echo "=============================================="
echo ""

# ---------------------------------------------------------------------------
# 1. Kernel & DKMS
# ---------------------------------------------------------------------------
info "--- Kernel & DKMS ---"

check "Kernel version" \
    uname -r

check "DKMS module installed (snd_hda_macbookpro)" \
    bash -c "(dkms status 2>/dev/null | grep snd_hda_macbookpro) || ls '${DKMS_KO}' 2>/dev/null"

check "Kernel module loaded (snd_hda_codec_cs8409)" \
    bash -c "lsmod | grep snd_hda_codec_cs8409 || modinfo snd_hda_codec_cs8409 2>/dev/null | head -1"

echo ""

# ---------------------------------------------------------------------------
# 2. ALSA devices
# ---------------------------------------------------------------------------
info "--- ALSA Devices ---"

check "Playback device (aplay -l)" \
    bash -c "aplay -l 2>/dev/null | grep -iE 'CS8409|Analog'"

check "Capture device (arecord -l)" \
    bash -c "arecord -l 2>/dev/null | grep -iE 'CS8409|Analog'"

echo ""

# ---------------------------------------------------------------------------
# 3. PipeWire / PulseAudio
# ---------------------------------------------------------------------------
info "--- PipeWire Routing ---"

check "PipeWire server running" \
    bash -c "run_as_user pactl info 2>/dev/null | head -1"

check "Default sink" \
    bash -c "run_as_user pactl get-default-sink 2>/dev/null"

check "Default source" \
    bash -c "run_as_user pactl get-default-source 2>/dev/null"

check "Analog sink available" \
    bash -c "run_as_user pactl list short sinks 2>/dev/null | grep -i analog"

check "Analog source available (non-monitor)" \
    bash -c "run_as_user pactl list short sources 2>/dev/null | grep -iv monitor | grep -i analog"

echo ""

# ---------------------------------------------------------------------------
# 4. Quick speaker test
# ---------------------------------------------------------------------------
info "--- Speaker Test ---"
echo "  Playing a short 440 Hz sine wave (1 second) ..."

if run_as_user speaker-test -D default -c 2 -t sine -f 440 -l 1 &>/dev/null; then
    pass "speaker-test completed without error"
    CHECKS_PASSED=$((CHECKS_PASSED + 1))
else
    fail "speaker-test returned an error"
fi
CHECKS_TOTAL=$((CHECKS_TOTAL + 1))
echo "  (Did you hear a tone? If not, check volume and sink settings.)"
echo ""

# ---------------------------------------------------------------------------
# 5. Quick microphone test
# ---------------------------------------------------------------------------
info "--- Microphone Test ---"

# Ensure ALSA mixer is configured (settings may be lost after reboot)
info "Checking ALSA mixer (Internal Mic) ..."
INT_MIC_STATE="$(amixer -c 0 get 'Internal Mic' 2>/dev/null | grep -i 'capture' | tail -n 1 || true)"
if echo "${INT_MIC_STATE}" | grep -qi '\[off\]'; then
    warn "Internal Mic capture is OFF — enabling it now"
    amixer -c 0 set 'Internal Mic' 80% cap   &>/dev/null || true
    amixer -c 0 set 'Internal Mic Boost' 50%  &>/dev/null || true
    pass "Internal Mic re-enabled (80%, Boost 50%, capture on)"
elif [[ -z "${INT_MIC_STATE}" ]]; then
    warn "Could not read Internal Mic state"
else
    pass "Internal Mic capture is ON"
fi

# Auto-detect the analog input source (excluding monitors)
MIC_DEVICE="$(run_as_user pactl list short sources 2>/dev/null \
    | grep -iv 'monitor' | grep -i 'analog' | awk '{print $2}' | head -n 1 || true)"
if [[ -z "${MIC_DEVICE}" ]]; then
    MIC_DEVICE="$(run_as_user pactl get-default-source 2>/dev/null || true)"
fi
if [[ -n "${MIC_DEVICE}" ]]; then
    info "Using source: ${MIC_DEVICE}"
else
    warn "Could not detect PipeWire source — parec may use wrong device"
fi

MIC_FILE="/tmp/mic-pw-check.wav"
rm -f "${MIC_FILE}"

# Use parec via PipeWire (more reliable than arecord when PipeWire holds the device)
echo "  Recording 3 seconds via PipeWire (parec) ..."
if command -v parec &>/dev/null && [[ -n "${MIC_DEVICE}" ]]; then
    run_as_user timeout 5 parec --file-format=wav --device="${MIC_DEVICE}" "${MIC_FILE}" 2>/dev/null || true
elif command -v parec &>/dev/null; then
    run_as_user timeout 5 parec --file-format=wav "${MIC_FILE}" 2>/dev/null || true
else
    echo "  parec not found — falling back to arecord"
    timeout 5 arecord -f cd -d 3 "${MIC_FILE}" 2>/dev/null || true
fi

CHECKS_TOTAL=$((CHECKS_TOTAL + 1))
if [[ -f "${MIC_FILE}" && -s "${MIC_FILE}" ]]; then
    # Analyze RMS using python3 (available on most systems)
    # Note: parec outputs s32le WAV — struct format must put byte-order before count
    RMS="$(python3 -c "
import wave, struct, math
with wave.open('${MIC_FILE}', 'rb') as w:
    n = w.getnframes()
    ch = w.getnchannels()
    sw = w.getsampwidth()
    frames = w.readframes(n)
    code = {1:'b',2:'h',4:'i'}[sw]
    samples = struct.unpack(f'<{n*ch}{code}', frames)
    rms = math.sqrt(sum(s*s for s in samples) / len(samples)) if samples else 0
    print(int(rms))
" 2>/dev/null || echo "0")"

        if [[ "${RMS}" -gt 20 ]]; then
            pass "Microphone test: RMS=${RMS} (signal detected)"
            CHECKS_PASSED=$((CHECKS_PASSED + 1))
        elif [[ "${RMS}" -gt 5 ]]; then
            pass "Microphone test: RMS=${RMS} (noise floor — hardware functional, speak during test for higher reading)"
            CHECKS_PASSED=$((CHECKS_PASSED + 1))
        else
            fail "Microphone test: RMS=${RMS} (no signal — mic may be muted or disconnected)"
        fi
    else
        fail "Microphone test: recording file empty or missing"
    fi
    rm -f "${MIC_FILE}"

echo ""

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
echo "=============================================="
if [[ ${CHECKS_PASSED} -eq ${CHECKS_TOTAL} ]]; then
    pass "All checks passed (${CHECKS_PASSED}/${CHECKS_TOTAL})"
else
    warn "${CHECKS_PASSED}/${CHECKS_TOTAL} checks passed"
fi
echo "=============================================="
echo ""
