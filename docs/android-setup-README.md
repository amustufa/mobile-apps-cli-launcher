# Android Setup (android-cli-setup.sh)

This guide explains the cross‑platform setup helper `android-cli-setup.sh` used to prepare machines for `android-cli.sh`.

## What It Does
- Installs Docker (Docker Desktop on macOS, Docker Engine on Ubuntu)
- Optionally installs JDK 11 (recommended for AGP 7.x host builds)
- Optionally installs Android commandline‑tools + platform‑tools (adb)
- Optionally installs emulator + a system image and creates an AVD
- Prints exports to add to your shell profile and verifies the tools

## Supported Platforms
- macOS (Intel/Apple Silicon) via Homebrew
- Ubuntu (apt). Other Linux distros are not automatically handled.

## Common Usage
- Basic Docker setup and verify:
  - `./android-cli-setup.sh`
- Install Java 11:
  - `./android-cli-setup.sh --java11`
- Install Android SDK tools (cmdline-tools + platform-tools):
  - `./android-cli-setup.sh --with-android-sdk`
- Install emulator + system image and create an AVD:
  - `./android-cli-setup.sh --with-android-sdk --system-image "system-images;android-32;google_apis;x86_64" --avd emu-api32 --create-avd`
- Set custom SDK location and run non‑interactive:
  - `./android-cli-setup.sh --with-android-sdk --sdk-root "$HOME/Android" --non-interactive`

## Flags
- `--non-interactive`: Do not prompt; assume defaults and continue
- `--java11`: Install JDK 11
- `--with-android-sdk`: Install Android commandline-tools + platform-tools (adb)
- `--sdk-root <path>`: SDK installation root (default: `$ANDROID_SDK_ROOT`/`$ANDROID_HOME`/`$HOME/Android`)
- `--system-image "<id>`": System image to install (e.g., `"system-images;android-32;google_apis;x86_64"`)
- `--avd <name>`: AVD name to create when `--create-avd` is set
- `--create-avd`: Create the AVD after installing the system image
- `-h, --help`: Print usage

## What Gets Installed
- macOS
  - Docker Desktop (via Homebrew cask)
  - OpenJDK 11 (optional)
  - Android cmdline‑tools + platform‑tools (optional)
- Ubuntu
  - Docker Engine + CLI + Buildx + Compose plugins
  - Interactively offers to add the current user to the `docker` group (so you can run docker without sudo)
  - Notes that a re‑login is required (or `newgrp docker`) for changes to take effect
  - OpenJDK 11 (optional)
  - Android cmdline‑tools + platform‑tools (optional)

## Environment Exports
When `--with-android-sdk` is used, add the following to your shell profile:
- `export ANDROID_SDK_ROOT="/path/to/Android"`
- `export PATH="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"`

These ensure `sdkmanager`, `adb`, `avdmanager`, and `emulator` are on your PATH for host‑side emulator actions.

## System Images and AVDs
- Install a system image by ID (e.g., `system-images;android-32;google_apis;x86_64`).
- Create an AVD with `--create-avd --avd <name> --system-image "<id>"`.
- AVDs are stored under your user’s Android directories and are used by `android-cli.sh` for `emulator-start`/`install`.

## Proxies
If you are behind a proxy:
- Set `HTTP_PROXY`, `HTTPS_PROXY`, and `NO_PROXY` in your shell.
- `android-cli.sh` will forward these to Docker builds and runs.

## Verification
The script performs basic verification:
- `docker version` responds
- JDK 11 is installed when requested
- `sdkmanager`, `adb`, `avdmanager`, `emulator` are available on PATH when requested

For deeper checks across your project, run:
- `./android-cli.sh doctor --project-dir /path/to/project -f dev -t debug --avd <name> --system-image "system-images;android-32;google_apis;x86_64"`

## Troubleshooting
- Docker not responding
  - macOS: Start Docker Desktop and wait until it reports “Docker is running”.
  - Ubuntu: Ensure the service is running: `sudo systemctl status docker`.
- Permission denied on Docker socket (Ubuntu)
  - Ensure your user is in the `docker` group: `groups` should include `docker`.
  - If just added, log out and back in, or run `newgrp docker` in the current shell to refresh groups.
- Missing Android tools on PATH
  - Confirm `ANDROID_SDK_ROOT` and PATH exports are in your profile and reload your shell.
- AVD create prompts for hardware profile
  - The setup uses `--device pixel` with `echo "no" | avdmanager create ...` to avoid prompts.

## Fresh Machine Flow Example
- macOS or Ubuntu:
  - `./android-cli-setup.sh --java11 --with-android-sdk --system-image "system-images;android-32;google_apis;x86_64" --avd emu-api32 --create-avd`
- Verify and build with Docker:
  - `./android-cli.sh doctor  --project-dir /path/to/project -f dev -t debug --avd emu-api32 --system-image "system-images;android-32;google_apis;x86_64"`
  - `./android-cli.sh install --project-dir /path/to/project --docker -f dev -t debug --avd emu-api32 --create-avd`
