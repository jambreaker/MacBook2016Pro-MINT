# Linux MINT MacBookPro13,2 Setup

## Problem
A MacBookPro13,2 running Linux Mint 22.3 does not work fully out of the box. Typical issues are:

- Touchpad/keyboard require custom applespi drivers.
- Wi-Fi (Broadcom BCM43602) needs a matching NVRAM/firmware file.
- Audio (CS8409/Cirrus Logic) requires an additional DKMS driver and configuration.

This repository bundles the necessary installation steps into a single main script so that each component can be set up in a targeted and reproducible way.

## Goal
Make the following areas reliably usable on Linux Mint via a guided setup:

- applespi (Touchpad + Keyboard)
- Broadcom WLAN BCM43602
- Audio (CS8409/Cirrus Logic, PipeWire/ALSA)

## Project Structure

- `setup.sh` — Main installer with step selection
- `WLAN/install.sh` — Installs BCM43602 firmware/NVRAM and attempts a hot-reload without reboot
- `WLAN/brcmfmac43602-pcie.txt` — NVRAM/firmware configuration
- `Audio/install.sh` — Installs snd_hda_macbookpro via DKMS and configures audio
- `Audio/scripts/audio-check.sh` — Optional post-reboot health-check script

## Prerequisites

- Linux Mint 22.3 (or compatible)
- Root privileges (sudo)
- Internet access
- `git` installed
- For step 1: SSH access to GitHub (the repository is cloned automatically when step 1 is selected):
  - `git@github.com:jambreaker/applespi-fix-MINT.git`

## Usage

1. Navigate to the project directory.
2. Run the main script as root:

```bash
sudo ./setup.sh
```

3. Select the desired steps:

- `1` = applespi driver + touchpad/keyboard
- `2` = Wi-Fi firmware (BCM43602)
- `3` = Audio (CS8409/Cirrus Logic)
- `all` = all steps

Notes:
- The applespi repository is only cloned when step 1 is selected.
- Keyboard layout is intentionally not a setup step yet and will be added later.

## Recommended Order

1. Run step 1 (applespi)
2. Run step 2 (Wi-Fi)
3. Run step 3 (Audio)
4. Reboot the system
5. Optional: run `audio-check.sh`

## Verification After Reboot

```bash
dkms status | grep snd_hda_macbookpro
lsmod | grep snd_hda_codec_cs8409
nmcli device status
```

Optional (if installed):

```bash
audio-check.sh
```

## Tested Environment

| Component | Detail |
|-----------|--------|
| Machine | Apple MacBookPro13,2 |
| OS | Linux Mint 22.3 Zena (base: Ubuntu 24.04 noble) |
| Kernel | 6.17.0-19-generic x86_64 |
| Input (applespi) | Apple SPI keyboard + touchpad (via iBridge, chip-ID: 05ac:8600) |
| Wi-Fi | Broadcom BCM43602 802.11ac (driver: brcmfmac, chip-ID: 14e4:43ba) |
| Audio | Intel Sunrise Point-LP HD Audio / CS8409 Cirrus Logic codec (chip-ID: 8086:9d70) |
| Audio server | PipeWire 1.0.5 + WirePlumber + pipewire-pulse + pipewire-alsa |
