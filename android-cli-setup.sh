#!/usr/bin/env bash

set -euo pipefail
set -E

# Cross-platform (macOS + Ubuntu) setup helper for android-cli.sh
# - Installs Docker (Docker Desktop on macOS; Docker Engine on Ubuntu)
# - Optionally installs Java 11 and Android Commandline Tools
# - Optionally installs platform-tools, emulator, and system image; can create an AVD
# - Verifies everything is healthy before you run android-cli.sh
#
# Usage examples:
#   ./android-cli-setup.sh                       # Install Docker only and verify
#   ./android-cli-setup.sh --java11              # Also install JDK 11
#   ./android-cli-setup.sh --with-android-sdk    # Install Android cmdline tools + platform-tools
#   ./android-cli-setup.sh --with-android-sdk --system-image "system-images;android-32;google_apis;x86_64" \
#       --avd emu-api32 --create-avd        # Install emulator + system image and create an AVD
#   ./android-cli-setup.sh --sdk-root "$HOME/Android" --non-interactive

OS_NAME=""
OS_ARCH=""
NON_INTERACTIVE=false
INSTALL_JAVA11=false
WITH_ANDROID_SDK=false
SDK_ROOT="${ANDROID_SDK_ROOT:-${ANDROID_HOME:-$HOME/Android}}"
SYSTEM_IMAGE=""
AVD_NAME=""
CREATE_AVD=false

ts() { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*"; }
info() { log "[INFO] $*"; }
warn() { log "[WARN] $*"; }
err()  { log "[ERR]  $*"; }

trap 'err "Setup failed on line $LINENO"' ERR

usage() {
  cat <<EOF
android-cli setup helper

Options:
  --non-interactive          Do not prompt; assume defaults and continue
  --java11                   Install JDK 11 (recommended for AGP 7.x host builds)
  --with-android-sdk         Install Android commandline-tools + platform-tools (adb)
  --sdk-root <path>          SDK installation root (default: $SDK_ROOT)
  --system-image <id>        Also install this system image (e.g., "system-images;android-32;google_apis;x86_64")
  --avd <name>               AVD name to create when --create-avd is set
  --create-avd               Create the AVD after installing the system image
  -h, --help                 Show this help

Examples:
  $0 --java11 --with-android-sdk --system-image "system-images;android-32;google_apis;x86_64" \\
     --avd emu-api32 --create-avd
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --non-interactive) NON_INTERACTIVE=true; shift;;
    --java11) INSTALL_JAVA11=true; shift;;
    --with-android-sdk) WITH_ANDROID_SDK=true; shift;;
    --sdk-root) SDK_ROOT="$2"; shift 2;;
    --system-image) SYSTEM_IMAGE="$2"; shift 2;;
    --avd) AVD_NAME="$2"; shift 2;;
    --create-avd) CREATE_AVD=true; shift;;
    -h|--help) usage; exit 0;;
    *) err "Unknown argument: $1"; usage; exit 2;;
  esac
done

detect_platform() {
  local u s
  u="$(uname -s)"; s="$(uname -m)"
  case "$u" in
    Darwin) OS_NAME="macos";;
    Linux)  OS_NAME="linux";;
    *) err "Unsupported OS: $u"; exit 3;;
  esac
  OS_ARCH="$s"
  info "Detected platform: $OS_NAME ($OS_ARCH)"
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    return 1
  fi
}

ask_yes_no() {
  local prompt="$1"; shift
  local default_yes=${1:-true}
  if [[ "$NON_INTERACTIVE" == true ]]; then
    if [[ "$default_yes" == true ]]; then return 0; else return 1; fi
  fi
  local yn
  if [[ "$default_yes" == true ]]; then
    read -r -p "$prompt [Y/n] " yn || yn=""
    [[ -z "$yn" || "$yn" =~ ^[Yy]$ ]]
  else
    read -r -p "$prompt [y/N] " yn || yn=""
    [[ "$yn" =~ ^[Yy]$ ]]
  fi
}

ensure_homebrew() {
  if require_cmd brew; then return 0; fi
  if [[ "$NON_INTERACTIVE" == true ]]; then
    err "Homebrew is required on macOS. Please install from https://brew.sh and re-run."
    exit 4
  fi
  info "Homebrew missing; installing..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  eval "$($(command -v brew) shellenv)"
}

install_docker_macos() {
  if require_cmd docker && docker version >/dev/null 2>&1; then
    info "Docker already installed and responding."
    return 0
  fi
  ensure_homebrew
  if ! brew list --cask docker >/dev/null 2>&1; then
    info "Installing Docker Desktop via Homebrew cask..."
    brew install --cask docker
  else
    info "Docker Desktop cask already installed."
  fi
  if pgrep -f "Docker.app" >/dev/null 2>&1; then
    info "Docker Desktop is running."
  else
    warn "Docker Desktop is not running. Launching..."
    open -a Docker || true
    warn "If Docker is not fully started, open it from Applications and wait until it reports 'Docker is running'."
  fi
}

install_docker_ubuntu() {
  if require_cmd docker && docker version >/dev/null 2>&1; then
    info "Docker already installed and responding."
    return 0
  fi
  info "Installing Docker Engine (Ubuntu)..."
  sudo apt-get update -y
  sudo apt-get install -y ca-certificates curl gnupg lsb-release
  sudo install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  sudo chmod a+r /etc/apt/keyrings/docker.gpg
  echo \
"deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
$(. /etc/os-release && echo $VERSION_CODENAME) stable" | \
    sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
  sudo apt-get update -y
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  if ! id -nG "$USER" 2>/dev/null | grep -q '\bdocker\b'; then
    if ask_yes_no "Allow running docker without sudo by adding '$USER' to the 'docker' group?" true; then
      info "Adding $USER to docker group (logout/login required to take effect)"
      sudo usermod -aG docker "$USER" || true
      warn "You must log out and back in for group changes to take effect."
      if ask_yes_no "Apply group changes in this shell by running 'newgrp docker' now?" false; then
        newgrp docker <<'EOF'
exit
EOF
      fi
    else
      warn "Skipping docker group addition. You will need 'sudo' for docker commands."
    fi
  fi
  sudo systemctl enable --now docker || true
}

verify_docker() {
  info "Verifying Docker engine..."
  if ! require_cmd docker; then
    err "docker command not found. Ensure Docker is installed and on PATH."
    exit 5
  fi
  if ! docker version >/dev/null 2>&1; then
    # Detect common permission error on Linux
    if [[ "$OS_NAME" == "linux" ]] && docker version 2>&1 | grep -qi "permission denied"; then
      if ! id -nG "$USER" 2>/dev/null | grep -q '\bdocker\b'; then
        if ask_yes_no "Detected docker permission error. Add '$USER' to 'docker' group now?" true; then
          sudo usermod -aG docker "$USER" || true
          warn "Group change applied. Log out and back in (or run 'newgrp docker') to use docker without sudo."
        else
          warn "Continuing without docker group change; docker may require 'sudo'."
        fi
      fi
    fi
    if [[ "$OS_NAME" == "macos" ]]; then
      err "Docker not responding. Start Docker Desktop and retry."
    else
      err "Docker not responding. Ensure the daemon is running: sudo systemctl status docker"
    fi
    exit 6
  fi
  info "Docker is available."
}

install_java11() {
  if java -version 2>&1 | grep -q '"11\.'; then
    info "Java 11 already present."
    return 0
  fi
  if [[ "$OS_NAME" == "macos" ]]; then
    ensure_homebrew
    brew install openjdk@11 || true
    info "OpenJDK 11 installed. You may need to export JAVA_HOME, e.g.:"
    echo "  export JAVA_HOME=\"$(/usr/libexec/java_home -v 11 2>/dev/null || echo /Library/Java/JavaVirtualMachines/openjdk-11*/Contents/Home)\""
  else
    sudo apt-get update -y
    sudo apt-get install -y openjdk-11-jdk
  fi
}

download_cmdline_tools() {
  local url zip tmp
  mkdir -p "$SDK_ROOT/cmdline-tools"
  if [[ "$OS_NAME" == "macos" ]]; then
    url="https://dl.google.com/android/repository/commandlinetools-mac-11076708_latest.zip"
  else
    url="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"
  fi
  tmp=$(mktemp)
  info "Downloading Android commandline-tools..."
  curl -fsSL "$url" -o "$tmp"
  info "Installing commandline-tools to $SDK_ROOT/cmdline-tools/latest"
  unzip -q -o "$tmp" -d "$SDK_ROOT/cmdline-tools"
  rm -f "$tmp"
  if [[ -d "$SDK_ROOT/cmdline-tools/latest" ]]; then
    :
  elif [[ -d "$SDK_ROOT/cmdline-tools/cmdline-tools" ]]; then
    mv "$SDK_ROOT/cmdline-tools/cmdline-tools" "$SDK_ROOT/cmdline-tools/latest"
  fi
}

ensure_android_sdk() {
  if [[ "$WITH_ANDROID_SDK" != true ]]; then return 0; fi
  info "Setting up Android SDK at $SDK_ROOT"
  mkdir -p "$SDK_ROOT"
  if ! require_cmd unzip; then
    if [[ "$OS_NAME" == "macos" ]]; then
      ensure_homebrew; brew install unzip
    else
      sudo apt-get update -y; sudo apt-get install -y unzip
    fi
  fi
  if ! require_cmd curl; then
    if [[ "$OS_NAME" == "macos" ]]; then
      ensure_homebrew; brew install curl
    else
      sudo apt-get update -y; sudo apt-get install -y curl
    fi
  fi
  download_cmdline_tools
  # Add to PATH for this session
  export ANDROID_SDK_ROOT="$SDK_ROOT"
  export PATH="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"

  # Install platform-tools always; install emulator/system image when requested
  yes | sdkmanager --sdk_root="$ANDROID_SDK_ROOT" --licenses || true
  sdkmanager --sdk_root="$ANDROID_SDK_ROOT" "platform-tools" || true
  if [[ -n "$SYSTEM_IMAGE" ]]; then
    sdkmanager --sdk_root="$ANDROID_SDK_ROOT" "emulator" "$SYSTEM_IMAGE" || true
  fi

  info "Android SDK tools installed. Consider adding to your shell profile:"
  echo "  export ANDROID_SDK_ROOT=\"$SDK_ROOT\""
  echo "  export PATH=\"\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$ANDROID_SDK_ROOT/emulator:\$PATH\""
}

ensure_avd() {
  if [[ "$WITH_ANDROID_SDK" != true ]] || [[ "$CREATE_AVD" != true ]]; then return 0; fi
  if [[ -z "$AVD_NAME" || -z "$SYSTEM_IMAGE" ]]; then
    warn "--create-avd requested but --avd and/or --system-image not provided; skipping AVD creation."
    return 0
  fi
  if avdmanager list avd | grep -q "Name: $AVD_NAME"; then
    info "AVD '$AVD_NAME' already exists."
    return 0
  fi
  info "Creating AVD '$AVD_NAME' using $SYSTEM_IMAGE"
  echo "no" | avdmanager create avd -n "$AVD_NAME" -k "$SYSTEM_IMAGE" --device pixel --force
}

verify_android_tools() {
  if [[ "$WITH_ANDROID_SDK" != true ]]; then return 0; fi
  info "Verifying Android tools presence"
  for c in sdkmanager adb avdmanager emulator; do
    if ! require_cmd "$c"; then
      err "$c not found on PATH; verify ANDROID_SDK_ROOT and PATH are set."
      exit 7
    fi
  done
  info "Android tools available."
}

main() {
  detect_platform
  case "$OS_NAME" in
    macos)
      install_docker_macos
      ;;
    linux)
      # Prefer Ubuntu; bail out if apt isn’t available
      if ! command -v apt-get >/dev/null 2>&1; then
        err "This setup currently supports Ubuntu (apt)."; exit 8
      fi
      install_docker_ubuntu
      ;;
  esac
  verify_docker

  if [[ "$INSTALL_JAVA11" == true ]]; then
    install_java11
  fi

  if [[ "$WITH_ANDROID_SDK" == true ]]; then
    ensure_android_sdk
    ensure_avd
    verify_android_tools
  fi

  info "Setup complete. You can now run android-cli.sh"
}

main "$@"
