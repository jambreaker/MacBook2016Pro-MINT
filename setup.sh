#!/usr/bin/env bash
# ==========================================================================
# setup.sh - Main installer for Linux MINT MacBook setup
#
# Runs installers from subfolders.
# Installation steps are selected up front via number list.
#
# Usage: sudo ./setup.sh
# ==========================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
info()  { echo -e "\033[1;34m[INFO]\033[0m  $*"; }
ok()    { echo -e "\033[1;32m[OK]\033[0m    $*"; }
warn()  { echo -e "\033[1;33m[WARN]\033[0m  $*"; }
error() { echo -e "\033[1;31m[ERROR]\033[0m $*"; }

run_step() {
	local index="$1"
	local total="$2"
	local label="$3"
	local script_path="$4"

	echo ""
	info "[${index}/${total}] ${label}"

	if [[ ! -f "$script_path" ]]; then
		warn "Installer not found: $script_path"
		return 0
	fi

	if [[ ! -x "$script_path" ]]; then
		info "Installer is not executable, setting +x: $script_path"
		chmod +x "$script_path"
	fi

	info "Starting: $script_path"
	"$script_path"
	ok "Completed: ${label}"
}

ensure_applespi_repo() {
	local repo_dir="${SCRIPT_DIR}/applespi-fix-MINT"
	local repo_url="git@github.com:jambreaker/applespi-fix-MINT.git"

	if [[ -d "$repo_dir/.git" ]]; then
		info "applespi repository already exists: $repo_dir"
		return 0
	fi

	if ! command -v git >/dev/null 2>&1; then
		error "git is not installed. Please install git and run again."
		exit 1
	fi

	info "applespi repository missing, running checkout ..."
	if ! git clone "$repo_url" "$repo_dir"; then
		error "Checkout failed: $repo_url"
		error "Please verify SSH access and network connectivity, then rerun setup.sh."
		exit 1
	fi
	ok "Checkout successful: $repo_dir"
}

# --------------------------------------------------------------------------
# Pre-flight checks
# --------------------------------------------------------------------------
if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
	error "This script must run as root:"
	echo "  sudo $0"
	exit 1
fi

echo ""
echo "=============================================="
echo "  Linux MINT Setup (Main Script)"
echo "=============================================="
echo "  Base directory: ${SCRIPT_DIR}"
echo "=============================================="
echo ""
echo "This script runs installers from subfolders."
echo "Steps are selected up front via a numeric list."

# --------------------------------------------------------------------------
# Steps
# --------------------------------------------------------------------------
TOTAL_STEPS=3

echo ""
echo "Available steps:"
echo "  1) applespi driver + touchpad/keyboard"
echo "  2) Wi-Fi firmware (BCM43602)"
echo "  3) Audio (CS8409/Cirrus Logic)"
echo ""
echo "Input examples:"
echo "  1 2    -> runs step 1 and 2"
echo "  2      -> runs only step 2"
echo "  all    -> runs all steps"
echo ""

declare -A SELECTED_STEPS=()
while true; do
	selection_raw=""
	read -r -p "Select steps: " selection_raw </dev/tty || selection_raw=""

	selection_raw="${selection_raw//,/ }"
	selection_raw="${selection_raw//;/ }"

	if [[ -z "${selection_raw// }" ]]; then
		warn "No selection detected. Please try again."
		continue
	fi

	if [[ "${selection_raw,,}" == "all" ]]; then
		SELECTED_STEPS[1]=1
		SELECTED_STEPS[2]=1
		SELECTED_STEPS[3]=1
		break
	fi

	valid=1
	for token in $selection_raw; do
		if [[ "$token" == "1" || "$token" == "2" || "$token" == "3" ]]; then
			SELECTED_STEPS["$token"]=1
		else
			warn "Invalid selection: '$token' (allowed: 1, 2, 3, all)"
			valid=0
			break
		fi
	done

	if [[ "$valid" -eq 1 ]]; then
		break
	fi

	SELECTED_STEPS=()
done

echo ""
info "Starting selected steps ..."

if [[ -n "${SELECTED_STEPS[1]+x}" ]]; then
	ensure_applespi_repo
	run_step "1" "$TOTAL_STEPS" "applespi driver + touchpad/keyboard" \
		"${SCRIPT_DIR}/applespi-fix-MINT/install.sh"
else
	info "[1/${TOTAL_STEPS}] Skipped: applespi driver + touchpad/keyboard"
fi

if [[ -n "${SELECTED_STEPS[2]+x}" ]]; then
	run_step "2" "$TOTAL_STEPS" "Wi-Fi firmware (BCM43602)" \
		"${SCRIPT_DIR}/WLAN/install.sh"
else
	info "[2/${TOTAL_STEPS}] Skipped: Wi-Fi firmware (BCM43602)"
fi

if [[ -n "${SELECTED_STEPS[3]+x}" ]]; then
	run_step "3" "$TOTAL_STEPS" "Audio (CS8409/Cirrus Logic)" \
		"${SCRIPT_DIR}/Audio/install.sh"
else
	info "[3/${TOTAL_STEPS}] Skipped: Audio (CS8409/Cirrus Logic)"
fi

echo ""
ok "setup.sh completed."
echo ""
echo "Note: If some drivers are not active immediately, a reboot is recommended."

