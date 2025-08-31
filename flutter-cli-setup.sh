#!/usr/bin/env bash

set -euo pipefail
set -E

# Cross-platform (macOS + Ubuntu) setup helper for flutter-cli.sh
# - Installs Docker (Docker Desktop on macOS; Docker Engine on Ubuntu)
# - Optionally installs Flutter SDK
# - Optionally installs Android Commandline Tools and emulator components
# - Can create an AVD and verifies tools
#
# Examples:
#   ./flutter-cli-setup.sh --install-flutter
#   ./flutter-cli-setup.sh --install-flutter --channel stable --flutter-dir "$HOME/flutter"
#   ./flutter-cli-setup.sh --with-android-sdk --sdk-root "$HOME/Android" \
#       --system-image "system-images;android-33;google_apis;x86_64" --avd pixel-api33 --create-avd
#   ./flutter-cli-setup.sh --non-interactive

OS_NAME=""
OS_ARCH=""
NON_INTERACTIVE=false
INSTALL_FLUTTER=false
FLUTTER_DIR="${FLUTTER_HOME:-$HOME/flutter}"
FLUTTER_CHANNEL="stable"  # stable|beta|master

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
flutter-cli setup helper

Options:
  --non-interactive          Do not prompt; assume defaults and continue
  --install-flutter          Install Flutter SDK
  --flutter-dir <path>       Flutter installation dir (default: $FLUTTER_DIR)
  --channel <name>           Flutter channel: stable|beta|master (default: stable)
  --with-android-sdk         Install Android commandline-tools + platform-tools (adb)
  --sdk-root <path>          Android SDK root (default: $SDK_ROOT)
  --system-image <id>        Install this system image (e.g., "system-images;android-33;google_apis;x86_64")
  --avd <name>               AVD name to create when --create-avd is set
  --create-avd               Create the AVD after installing the system image
  -h, --help                 Show this help

Examples:
  $0 --install-flutter --with-android-sdk --system-image "system-images;android-33;google_apis;x86_64" \\
     --avd pixel-api33 --create-avd
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --non-interactive) NON_INTERACTIVE=true; shift;;
    --install-flutter) INSTALL_FLUTTER=true; shift;;
    --flutter-dir) FLUTTER_DIR="$2"; shift 2;;
    --channel) FLUTTER_CHANNEL="$2"; shift 2;;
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

require_cmd() { command -v "$1" >/dev/null 2>&1; }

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
    err "Homebrew is required on macOS. Install from https://brew.sh and re-run."
    exit 4
  fi
  info "Homebrew missing; installing..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  eval "$($(command -v brew) shellenv)"
}

install_docker_macos() {
  if require_cmd docker && docker version >/dev/null 2>&1; then info "Docker already installed and responding."; return 0; fi
  ensure_homebrew
  if ! brew list --cask docker >/dev/null 2>&1; then info "Installing Docker Desktop..."; brew install --cask docker; else info "Docker Desktop cask already installed."; fi
  if ! pgrep -f "Docker.app" >/dev/null 2>&1; then warn "Launching Docker Desktop..."; open -a Docker || true; fi
}

install_docker_ubuntu() {
  if require_cmd docker && docker version >/dev/null 2>&1; then info "Docker already installed and responding."; return 0; fi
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
  if ! require_cmd docker; then err "docker command not found."; exit 5; fi
  if ! docker version >/dev/null 2>&1; then
    if [[ "$OS_NAME" == "linux" ]] && docker version 2>&1 | grep -qi "permission denied"; then
      if ! id -nG "$USER" 2>/dev/null | grep -q '\bdocker\b'; then
        if ask_yes_no "Detected docker permission error. Add '$USER' to 'docker' group now?" true; then
          sudo usermod -aG docker "$USER" || true
          warn "Group change applied. Log out/in or run 'newgrp docker'."
        else
          warn "Continuing without docker group change; docker may require 'sudo'."
        fi
      fi
    fi
    if [[ "$OS_NAME" == "macos" ]]; then err "Docker not responding. Start Docker Desktop and retry."; else err "Docker not responding. Ensure daemon is running: sudo systemctl status docker"; fi
    exit 6
  fi
  info "Docker is available."
}

install_flutter_macos() {
  if require_cmd flutter; then info "Flutter already on PATH: $(flutter --version 2>/dev/null | head -n1)"; return 0; fi
  ensure_homebrew
  if brew list --cask flutter >/dev/null 2>&1; then
    info "Flutter cask already installed."; return 0
  fi
  if ask_yes_no "Install Flutter via Homebrew cask?" true; then
    brew install --cask flutter || true
  else
    info "Cloning Flutter repo to $FLUTTER_DIR (channel: $FLUTTER_CHANNEL)"
    mkdir -p "$(dirname "$FLUTTER_DIR")"
    git clone -b "$FLUTTER_CHANNEL" --depth 1 https://github.com/flutter/flutter.git "$FLUTTER_DIR"
    info "Add to your shell profile: export PATH=\"$FLUTTER_DIR/bin:\$PATH\""
  fi
}

install_flutter_ubuntu() {
  if require_cmd flutter; then info "Flutter already on PATH: $(flutter --version 2>/dev/null | head -n1)"; return 0; fi
  if command -v snap >/dev/null 2>&1; then
    if ask_yes_no "Install Flutter via snap?" true; then sudo snap install flutter --classic || true; fi
  fi
  if ! require_cmd flutter; then
    info "Cloning Flutter repo to $FLUTTER_DIR (channel: $FLUTTER_CHANNEL)"
    sudo apt-get update -y || true
    sudo apt-get install -y git xz-utils curl unzip || true
    mkdir -p "$(dirname "$FLUTTER_DIR")"
    git clone -b "$FLUTTER_CHANNEL" --depth 1 https://github.com/flutter/flutter.git "$FLUTTER_DIR"
    info "Add to your shell profile: export PATH=\"$FLUTTER_DIR/bin:\$PATH\""
  fi
}

post_install_flutter() {
  if ! require_cmd flutter; then
    # Try using installed path
    if [[ -x "$FLUTTER_DIR/bin/flutter" ]]; then PATH="$FLUTTER_DIR/bin:$PATH"; fi
  fi
  if require_cmd flutter; then
    flutter --version || true
    flutter config --no-analytics || true
    flutter precache --android || true
    flutter doctor -v || true
  else
    warn "Flutter not found on PATH. Ensure PATH includes $FLUTTER_DIR/bin"
  fi
}

download_cmdline_tools() {
  local url tmp
  mkdir -p "$SDK_ROOT/cmdline-tools"
  if [[ "$OS_NAME" == "macos" ]]; then url="https://dl.google.com/android/repository/commandlinetools-mac-11076708_latest.zip"; else url="https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip"; fi
  tmp=$(mktemp)
  info "Downloading Android commandline-tools..."
  curl -fsSL "$url" -o "$tmp"
  info "Installing commandline-tools to $SDK_ROOT/cmdline-tools/latest"
  unzip -q -o "$tmp" -d "$SDK_ROOT/cmdline-tools"
  rm -f "$tmp"
  if [[ -d "$SDK_ROOT/cmdline-tools/latest" ]]; then :; elif [[ -d "$SDK_ROOT/cmdline-tools/cmdline-tools" ]]; then mv "$SDK_ROOT/cmdline-tools/cmdline-tools" "$SDK_ROOT/cmdline-tools/latest"; fi
}

ensure_android_sdk() {
  if [[ "$WITH_ANDROID_SDK" != true ]]; then return 0; fi
  info "Setting up Android SDK at $SDK_ROOT"
  mkdir -p "$SDK_ROOT"
  if ! require_cmd unzip; then if [[ "$OS_NAME" == "macos" ]]; then ensure_homebrew; brew install unzip; else sudo apt-get update -y; sudo apt-get install -y unzip; fi; fi
  if ! require_cmd curl; then if [[ "$OS_NAME" == "macos" ]]; then ensure_homebrew; brew install curl; else sudo apt-get update -y; sudo apt-get install -y curl; fi; fi
  download_cmdline_tools
  export ANDROID_SDK_ROOT="$SDK_ROOT"
  export PATH="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"
  yes | sdkmanager --sdk_root="$ANDROID_SDK_ROOT" --licenses || true
  sdkmanager --sdk_root="$ANDROID_SDK_ROOT" "platform-tools" || true
  if [[ -n "$SYSTEM_IMAGE" ]]; then sdkmanager --sdk_root="$ANDROID_SDK_ROOT" "emulator" "$SYSTEM_IMAGE" || true; fi
  info "Android SDK tools installed. Consider adding to your shell profile:"
  echo "  export ANDROID_SDK_ROOT=\"$SDK_ROOT\""
  echo "  export PATH=\"\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$ANDROID_SDK_ROOT/emulator:\$PATH\""
}

ensure_avd() {
  if [[ "$WITH_ANDROID_SDK" != true ]] || [[ "$CREATE_AVD" != true ]]; then return 0; fi
  if [[ -z "$AVD_NAME" || -z "$SYSTEM_IMAGE" ]]; then warn "--create-avd requested but --avd and/or --system-image missing; skipping."; return 0; fi
  if avdmanager list avd | grep -q "Name: $AVD_NAME"; then info "AVD '$AVD_NAME' already exists."; return 0; fi
  info "Creating AVD '$AVD_NAME' using $SYSTEM_IMAGE"; echo "no" | avdmanager create avd -n "$AVD_NAME" -k "$SYSTEM_IMAGE" --device pixel --force
}

verify_android_tools() {
  if [[ "$WITH_ANDROID_SDK" != true ]]; then return 0; fi
  info "Verifying Android tools presence"
  for c in sdkmanager adb avdmanager emulator; do if ! require_cmd "$c"; then err "$c not found on PATH; verify ANDROID_SDK_ROOT and PATH."; exit 7; fi; done
  info "Android tools available."
}

main() {
  detect_platform
  case "$OS_NAME" in
    macos)
      install_docker_macos
      ;;
    linux)
      if ! command -v apt-get >/dev/null 2>&1; then err "This setup currently supports Ubuntu (apt)."; exit 8; fi
      install_docker_ubuntu
      ;;
  esac
  verify_docker

  if [[ "$INSTALL_FLUTTER" == true ]]; then
    if [[ "$OS_NAME" == "macos" ]]; then install_flutter_macos; else install_flutter_ubuntu; fi
  fi

  if [[ "$WITH_ANDROID_SDK" == true ]]; then
    ensure_android_sdk
    ensure_avd
    verify_android_tools
  fi

  post_install_flutter
  info "Setup complete. You can now run flutter-cli.sh"
}

main "$@"

