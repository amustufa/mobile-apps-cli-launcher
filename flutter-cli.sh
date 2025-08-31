#!/usr/bin/env bash

set -euo pipefail
set -E

# Flutter CLI helper for building and running Flutter (Dart) apps without Android Studio.
# Mirrors features from android-cli.sh: per-project logs/workspace/outputs, Dockerized builds,
# emulator integration, and resilient logging.
#
# Examples:
#   ./flutter-cli.sh assemble -p /path/to/flutter_project -f dev -t debug --docker
#   ./flutter-cli.sh install  -p /path/to/flutter_project -f dev -t debug --avd pixel-api33 --create-avd
#   ./flutter-cli.sh bundle   -p /path/to/flutter_project -f prod -t release --docker
#   ./flutter-cli.sh doctor   -p /path/to/flutter_project

ACTION="install"          # assemble | install | bundle | clean | emulator-create | emulator-start | doctor
PROJECT_DIR=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_NAME=""
PROJECT_BASE_DIR=""

# Build inputs
FLAVOR=""                # optional (may be empty if project has no flavors)
EFFECTIVE_FLAVOR=""
BUILD_TYPE="debug"       # debug | release | profile
AVD_NAME="flutter-api33" # default emulator name
CREATE_AVD=false

# Logging + workspace
VERBOSE=false
LOG_FILE=""
LOGS_DIR=""
WORKSPACE_DIR=""
OUTPUTS_DIR=""
WORKSPACE_FALLBACK_USED=false

# Docker related
USE_DOCKER=false
DOCKER_IMAGE=""
DOCKER_REBUILD=false
SYSTEM_IMAGE="system-images;android-33;google_apis;x86_64"
DRY_RUN=false

usage() {
  cat <<EOF
Usage: $0 <action> [options]

Actions:
  assemble            flutter build apk for given flavor/mode
  install             Build APK and install on device/emulator
  bundle              flutter build appbundle (AAB)
  clean               flutter clean
  emulator-create     Create an AVD named via --avd
  emulator-start      Start the AVD and wait until boot completes
  doctor              Diagnose environment for Flutter + Android

Options:
  -p, --project-dir <path>  Flutter project root (contains pubspec.yaml)
  -f, --flavor <name>       Product flavor (optional)
  -t, --type <name>         Build mode: debug|release|profile (default: debug)
  -n, --avd <name>          AVD name (default: flutter-api33)
      --create-avd          Create AVD automatically if missing (for install)
  -v, --verbose             Enable bash xtrace and detailed logging
      --log-file <path>     Write logs to this file (default: timestamped under .projects)
      --docker              Build inside Docker and export artifacts
      --docker-image <name> Use this Docker image instead of auto-building
      --docker-rebuild      Force rebuild the Docker image
      --system-image <id>   Android system image for AVD creation
      --dry-run             Print actions/commands without executing
  -h, --help                Show this help

Examples:
  $0 assemble --project-dir /path/to/flutter_project -f dev -t debug
  $0 install  --project-dir /path/to/flutter_project -f dev -t debug --avd pixel-api33 --create-avd
  $0 bundle   --project-dir /path/to/flutter_project -f prod -t release --docker
  $0 emulator-create --project-dir /path/to/flutter_project --avd pixel-api33
  $0 emulator-start  --project-dir /path/to/flutter_project --avd pixel-api33
EOF
}

if [[ $# -lt 1 ]]; then
  usage
  exit 1
fi

ACTION="$1"; shift || true

while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--project-dir) PROJECT_DIR="$2"; shift 2;;
    -f|--flavor) FLAVOR="$2"; shift 2;;
    -t|--type) BUILD_TYPE="$2"; shift 2;;
    -n|--avd) AVD_NAME="$2"; shift 2;;
    --create-avd) CREATE_AVD=true; shift;;
    -v|--verbose) VERBOSE=true; shift;;
    --log-file) LOG_FILE="$2"; shift 2;;
    --docker) USE_DOCKER=true; shift;;
    --docker-image) DOCKER_IMAGE="$2"; shift 2;;
    --docker-rebuild) DOCKER_REBUILD=true; shift;;
    --system-image) SYSTEM_IMAGE="$2"; shift 2;;
    --dry-run) DRY_RUN=true; shift;;
    -h|--help) usage; exit 0;;
    *) echo "[ERR] Unknown argument: $1" >&2; usage; exit 2;;
  esac
done

# Validate project directory
if [[ -z "$PROJECT_DIR" ]]; then
  echo "[ERR] --project-dir is required" >&2
  usage
  exit 2
fi
if [[ ! -d "$PROJECT_DIR" ]]; then
  echo "[ERR] Project directory not found: $PROJECT_DIR" >&2
  exit 2
fi
if [[ ! -f "$PROJECT_DIR/pubspec.yaml" ]]; then
  echo "[ERR] Not a Flutter project (pubspec.yaml missing): $PROJECT_DIR" >&2
  exit 2
fi

# Derive project-scoped directories under the script directory
PROJECT_NAME="$(basename "$PROJECT_DIR")"
PROJECT_BASE_DIR="$SCRIPT_DIR/.projects/$PROJECT_NAME"
LOGS_DIR="$PROJECT_BASE_DIR/logs"
WORKSPACE_DIR="$PROJECT_BASE_DIR/workspace"
OUTPUTS_DIR="$PROJECT_BASE_DIR/outputs"

ensure_writable_dir() {
  local dir="$1"
  mkdir -p "$dir" >/dev/null 2>&1 || true
  [[ -w "$dir" ]] && echo "$dir" && return 0
  return 1
}

# Ensure logs dir writable; fallback if needed
if ! ensure_writable_dir "$LOGS_DIR" >/dev/null; then
  LOGS_DIR="$PROJECT_BASE_DIR/logs-u$(id -u)"
  mkdir -p "$LOGS_DIR" >/dev/null 2>&1 || true
fi

ensure_workspace_subdirs() {
  local base="$1"
  mkdir -p "$base/.pub-cache" "$base/.android-sdk" "$base/.gradle-cache" "$base/.home" >/dev/null 2>&1 || true
  [[ -w "$base/.pub-cache" && -w "$base/.android-sdk" && -w "$base/.gradle-cache" && -w "$base/.home" ]]
}

if ! ensure_workspace_subdirs "$WORKSPACE_DIR"; then
  alt="$PROJECT_BASE_DIR/workspace-u$(id -u)"
  if [[ -e "$alt" ]] && [[ ! -w "$alt" ]]; then alt="$alt-$(date +%s)"; fi
  mkdir -p "$alt" >/dev/null 2>&1 || true
  if ensure_workspace_subdirs "$alt"; then
    WORKSPACE_DIR="$alt"
    WORKSPACE_FALLBACK_USED=true
  fi
fi

if [[ -z "$LOG_FILE" ]]; then
  NOW_TS="$(date +%Y%m%d-%H%M%S)"
  LOG_FILE="$LOGS_DIR/flutter-cli-$NOW_TS.log"
fi

# Logging helpers
ts() { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*"; }
info() { log "[INFO] $*"; }
warn() { log "[WARN] $*"; }
err()  { log "[ERR]  $*"; }

STEP_NUM=0
start_step() {
  STEP_NUM=$((STEP_NUM+1))
  echo "----------------------------------------"
  log "==> Step $STEP_NUM: $*"
  echo "----------------------------------------"
}

run_cmd() {
  if [[ "$DRY_RUN" == true ]]; then echo "+ $*"; else "$@"; fi
}
run_sh() {
  if [[ "$DRY_RUN" == true ]]; then echo "+ $*"; else bash -lc "$*"; fi
}

# Run a shell command within the Flutter project directory
run_in_project() {
  local cmd="$*"
  if [[ "$DRY_RUN" == true ]]; then
    echo "+ (cd '$PROJECT_DIR' && $cmd)"
  else
    (cd "$PROJECT_DIR" && bash -lc "$cmd")
  fi
}

# Prepare logging file and tee
{ mkdir -p "$(dirname "$LOG_FILE")" || true; } >/dev/null 2>&1
echo >> "$LOG_FILE"
log "=== flutter-cli.sh session start (action=$ACTION flavor=${FLAVOR:-none} type=$BUILD_TYPE avd=$AVD_NAME) ===" >> "$LOG_FILE"
exec > >(tee -a "$LOG_FILE") 2>&1
if [[ "$VERBOSE" == true ]]; then set -x; fi
trap 'err "Script failed (line $LINENO). See $LOG_FILE for details."' ERR

# --------------- Helpers ---------------
require_cmd() { if ! command -v "$1" >/dev/null 2>&1; then err "Missing command: $1"; exit 3; fi }

sdk_root() {
  if [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then echo "$ANDROID_SDK_ROOT"; return; fi
  if [[ -n "${ANDROID_HOME:-}" ]]; then echo "$ANDROID_HOME"; return; fi
  echo ""; return 1
}

ensure_android_tools() {
  local root
  root="$(sdk_root || true)"
  if [[ -n "$root" ]]; then
    local add_paths=("$root/platform-tools" "$root/cmdline-tools/latest/bin" "$root/emulator" "$root/tools/bin")
    for p in "${add_paths[@]}"; do [[ -d "$p" && ":$PATH:" != *":$p:"* ]] && PATH="$p:$PATH"; done
  fi
  if [[ "$DRY_RUN" == true ]]; then info "Would verify adb/avdmanager/emulator presence"; else require_cmd adb; require_cmd avdmanager; require_cmd emulator; fi
}

ensure_flutter_host() {
  if [[ "$DRY_RUN" == true ]]; then info "Would verify flutter on host"; return 0; fi
  require_cmd flutter
  flutter --version || true
}

detect_compile_sdk() {
  local v
  v=$(grep -R "^[[:space:]]*compileSdk[[:space:]]\+" "$PROJECT_DIR/android/app/build.gradle" 2>/dev/null | head -n1 | awk '{print $2}') || true
  [[ -n "$v" ]] && echo "$v" || echo "33"
}

build_tools_for_sdk() {
  local sdk="$1"; case "$sdk" in 35) echo "35.0.0";; 34) echo "34.0.0";; 33) echo "33.0.2";; 32) echo "32.0.0";; *) echo "${sdk}.0.0";; esac
}

detect_build_tools_version() {
  local versions
  versions=$(grep -R --include='*.gradle*' -E "buildToolsVersion\s*[= ]\s*['\"][0-9]+\.[0-9]+\.[0-9]+['\"]" "$PROJECT_DIR/android" 2>/dev/null \
    | sed -E "s/.*buildToolsVersion\s*[= ]\s*['\"]([0-9.]+)['\"].*/\1/" | sort -u -V) || true
  if [[ -n "$versions" ]]; then echo "$versions" | tail -n1; else return 1; fi
}

desired_build_tools_version() {
  local sdk="$1"; local det; det="$(detect_build_tools_version || true)"; [[ -n "$det" ]] && echo "$det" || build_tools_for_sdk "$sdk"
}

validate_flavor() {
  local f="$1"
  [[ -z "$f" ]] && return 0
  local names
  names=$(detect_flavors || true)
  if [[ -z "$names" ]]; then
    warn "Flavor '$f' specified but no productFlavors found in android/app Gradle files; continuing without a flavor."
    EFFECTIVE_FLAVOR=""
    return 0
  fi
  if echo "$names" | tr ' ' '\n' | grep -qx "$f"; then
    EFFECTIVE_FLAVOR="$f"
    return 0
  fi
  warn "Flavor '$f' not found (available: $(echo "$names" | tr '\n' ' ')). Continuing without a flavor."
  EFFECTIVE_FLAVOR=""
  return 0
}

# Detect product flavors from Groovy or Kotlin DSL build files under android/app
detect_flavors() {
  local f_groovy="$PROJECT_DIR/android/app/build.gradle"
  local f_kts="$PROJECT_DIR/android/app/build.gradle.kts"
  local content=""; local out=""
  if [[ -f "$f_groovy" ]]; then
    content=$(sed -n '/productFlavors\s*{/,/}/p' "$f_groovy" 2>/dev/null || true)
    out+=$(echo "$content" | sed -n 's/^\s*\([A-Za-z0-9_][A-Za-z0-9_]*\)\s*{.*$/\1/p')$'\n'
  fi
  if [[ -f "$f_kts" ]]; then
    content=$(sed -n '/productFlavors\s*{/,/}/p' "$f_kts" 2>/dev/null || true)
    # Match create("name"), maybeCreate("name"), register("name") patterns
    out+=$(echo "$content" | sed -n 's/.*\bcreate(\"\([^\"]\+\)\").*/\1/p')$'\n'
    out+=$(echo "$content" | sed -n 's/.*\bmaybeCreate(\"\([^\"]\+\)\").*/\1/p')$'\n'
    out+=$(echo "$content" | sed -n 's/.*\bregister(\"\([^\"]\+\)\").*/\1/p')$'\n'
  fi
  echo "$out" | sed '/^\s*$/d' | sort -u
}

# ---------- Docker helpers ----------
docker_require() { require_cmd docker; }

flutter_channel() { echo "stable"; }

docker_image_tag() {
  local sdk bt proj ch
  sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"; ch="$(flutter_channel)"
  proj="$(echo "$PROJECT_NAME" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9._-]/-/g')"; [[ -z "$proj" ]] && proj="flutter-project"
  echo "${proj}-flutter-build:flutter-${ch}-sdk${sdk}-bt${bt}"
}

docker_build_image() {
  docker_require
  local sdk bt img df http_proxy https_proxy no_proxy
  sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"; img="${DOCKER_IMAGE:-$(docker_image_tag)}"
  http_proxy=${HTTP_PROXY:-}; https_proxy=${HTTPS_PROXY:-}; no_proxy=${NO_PROXY:-}

  if [[ "$DOCKER_REBUILD" != true ]] && docker image inspect "$img" >/dev/null 2>&1; then
    info "Using existing Docker image: $img"; echo "$img"; return 0
  fi

  start_step "Building Docker image $img (sdk=$sdk, build-tools=$bt)" 1>&2
  df=$(mktemp)
  cat > "$df" <<'DOCKERFILE'
ARG BASE_IMAGE=debian:stable-slim
FROM ${BASE_IMAGE}

ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG NO_PROXY
ENV http_proxy=$HTTP_PROXY \
    https_proxy=$HTTPS_PROXY \
    no_proxy=$NO_PROXY \
    DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      curl unzip ca-certificates git xz-utils zip \
      openjdk-17-jdk \
    && rm -rf /var/lib/apt/lists/*

# Android SDK
ENV ANDROID_SDK_ROOT=/opt/android-sdk
ARG CMDLINE_TOOLS_URL=https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
RUN mkdir -p ${ANDROID_SDK_ROOT}/cmdline-tools \
    && curl -fsSL "$CMDLINE_TOOLS_URL" -o /tmp/cmdline-tools.zip \
    && unzip -q /tmp/cmdline-tools.zip -d ${ANDROID_SDK_ROOT}/cmdline-tools \
    && mv ${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools ${ANDROID_SDK_ROOT}/cmdline-tools/latest \
    && rm /tmp/cmdline-tools.zip
ENV PATH=${PATH}:${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin:${ANDROID_SDK_ROOT}/platform-tools

# Flutter SDK
ENV FLUTTER_HOME=/opt/flutter
RUN git clone -b stable --depth 1 https://github.com/flutter/flutter.git ${FLUTTER_HOME}
ENV PATH=${PATH}:${FLUTTER_HOME}/bin

# Pre-accept licenses so builds are non-interactive
ARG COMPILE_SDK=33
ARG BUILD_TOOLS=33.0.2
RUN yes | sdkmanager --sdk_root=${ANDROID_SDK_ROOT} --licenses && \
    sdkmanager --sdk_root=${ANDROID_SDK_ROOT} \
      "platform-tools" \
      "platforms;android-${COMPILE_SDK}" \
      "build-tools;${BUILD_TOOLS}"

# Precache flutter artifacts for Android
RUN flutter --version && flutter config --no-analytics || true && flutter precache --android
DOCKERFILE

  mkdir -p "$PROJECT_BASE_DIR/generated" >/dev/null 2>&1 || true
  local safe_tag
  safe_tag=$(echo "$img" | sed 's/[^A-Za-z0-9._-]/-/g')
  cp "$df" "$PROJECT_BASE_DIR/generated/Dockerfile.flutter.$safe_tag" 2>/dev/null || true
  cp "$df" "$PROJECT_BASE_DIR/generated/Dockerfile.flutter.latest" 2>/dev/null || true

  local build_args=(
    --build-arg "COMPILE_SDK=$sdk"
    --build-arg "BUILD_TOOLS=$bt"
  )
  if [[ -n "$http_proxy" ]]; then build_args+=(--build-arg "HTTP_PROXY=$http_proxy"); fi
  if [[ -n "$https_proxy" ]]; then build_args+=(--build-arg "HTTPS_PROXY=$https_proxy"); fi
  if [[ -n "$no_proxy" ]]; then build_args+=(--build-arg "NO_PROXY=$no_proxy"); fi

  docker build -f "$df" -t "$img" "${build_args[@]}" . 1>&2
  rm -f "$df"
  echo "$img"
}

docker_run_flutter() {
  local cmd="$1"; shift || true
  local img
  img="${DOCKER_IMAGE:-$(docker_image_tag)}"
  if ! docker image inspect "$img" >/dev/null 2>&1 || [[ "$DOCKER_REBUILD" == true ]]; then
    img="$(docker_build_image)"
  else
    info "Using Docker image: $img"
  fi
  mkdir -p "$WORKSPACE_DIR/.pub-cache" "$WORKSPACE_DIR/.android-sdk" "$WORKSPACE_DIR/.gradle-cache" "$WORKSPACE_DIR/.home"
  local run_env=(
    -e ANDROID_SDK_ROOT=/workspace/.android-sdk
    -e PUB_CACHE=/workspace/.pub-cache
    -e GRADLE_USER_HOME=/workspace/.gradle-cache
    -e HOME=/workspace/.home
  )
  if [[ -n "${HTTP_PROXY:-}" ]]; then run_env+=( -e HTTP_PROXY="${HTTP_PROXY}" -e http_proxy="${HTTP_PROXY}" ); fi
  if [[ -n "${HTTPS_PROXY:-}" ]]; then run_env+=( -e HTTPS_PROXY="${HTTPS_PROXY}" -e https_proxy="${HTTPS_PROXY}" ); fi
  if [[ -n "${NO_PROXY:-}" ]]; then run_env+=( -e NO_PROXY="${NO_PROXY}" -e no_proxy="${NO_PROXY}" ); fi

  start_step "Docker run Flutter: $cmd"
  if [[ "$DRY_RUN" == true ]]; then
    echo "+ docker run --rm -u $(id -u):$(id -g) -v $PROJECT_DIR:/workspace -v $WORKSPACE_DIR/.pub-cache:/workspace/.pub-cache -v $WORKSPACE_DIR/.android-sdk:/workspace/.android-sdk -v $WORKSPACE_DIR/.gradle-cache:/workspace/.gradle-cache -v $WORKSPACE_DIR/.home:/workspace/.home -w /workspace ${run_env[*]} $img bash -lc \"flutter pub get && $cmd\""
  else
    docker run --rm \
      -u "$(id -u):$(id -g)" \
      -v "$PROJECT_DIR":/workspace \
      -v "$WORKSPACE_DIR/.pub-cache":/workspace/.pub-cache \
      -v "$WORKSPACE_DIR/.android-sdk":/workspace/.android-sdk \
      -v "$WORKSPACE_DIR/.gradle-cache":/workspace/.gradle-cache \
      -v "$WORKSPACE_DIR/.home":/workspace/.home \
      -w /workspace \
      "${run_env[@]}" \
      "$img" bash -lc "flutter pub get && $cmd"
  fi
}

# ---------- Actions ----------
preflight() {
  start_step "Preflight checks"
  info "Project root: $PROJECT_DIR"
  info "Workspace: $WORKSPACE_DIR"
  info "Logs dir: $LOGS_DIR"
  info "Outputs dir: $OUTPUTS_DIR"
  if [[ "$WORKSPACE_FALLBACK_USED" == true ]]; then warn "Using fallback workspace due to permissions on default path."; fi
  # Resolve flavor early to avoid passing invalid --flavor to Flutter
  EFFECTIVE_FLAVOR="$FLAVOR"; validate_flavor "$FLAVOR" || true
  info "Action: $ACTION, Flavor: ${EFFECTIVE_FLAVOR:-none}, Type: $BUILD_TYPE, Docker: $USE_DOCKER"
  if [[ "$USE_DOCKER" == true ]]; then
    docker_require
    docker version >/dev/null || err "Docker engine not responding"
    local sdk bt tag
    sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"; tag="${DOCKER_IMAGE:-$(docker_image_tag)}"
    info "Detected: compileSdk $sdk, buildTools $bt, image $tag"
  else
    ensure_flutter_host || true
    ensure_android_tools || true
  fi
}

flutter_build_flags() {
  local kind="$1" # apk|appbundle
  local flags=()
  case "$BUILD_TYPE" in
    debug) flags+=(--debug);;
    release) flags+=(--release);;
    profile) flags+=(--profile);;
    *) err "Unknown build type: $BUILD_TYPE"; exit 2;;
  esac
  if [[ -n "${EFFECTIVE_FLAVOR:-}" ]]; then flags+=(--flavor "$EFFECTIVE_FLAVOR"); fi
  if [[ "$kind" == apk ]]; then echo "flutter build apk ${flags[*]}"; else echo "flutter build appbundle ${flags[*]}"; fi
}

find_flutter_apk() {
  local dir="$PROJECT_DIR/build/app/outputs/flutter-apk"
  local apk
  if [[ -d "$dir" ]]; then apk=$(ls -t "$dir"/*.apk 2>/dev/null | head -n1 || true); fi
  if [[ -z "$apk" ]]; then err "No APK found under $dir after build."; exit 8; fi
  echo "$apk"
}

copy_build_outputs() {
  local dest_root="$OUTPUTS_DIR"
  local apk_src="$PROJECT_DIR/build/app/outputs/flutter-apk"
  local bundle_src="$PROJECT_DIR/build/app/outputs/bundle"
  local copied=false
  mkdir -p "$dest_root" >/dev/null 2>&1 || true
  if [[ -d "$apk_src" ]]; then
    local apk_dest="$dest_root/apk/${EFFECTIVE_FLAVOR:-default}/$BUILD_TYPE"
    mkdir -p "$apk_dest" >/dev/null 2>&1 || true
    if compgen -G "$apk_src/*.apk" > /dev/null; then
      start_step "Mirror APK outputs"
      if [[ "$DRY_RUN" == true ]]; then echo "+ cp -a '$apk_src/'*.apk '$apk_dest/'"; else cp -a "$apk_src"/*.apk "$apk_dest/" 2>/dev/null || true; fi
      info "APK(s) copied to: $apk_dest"; copied=true
    fi
  fi
  if [[ -d "$bundle_src" ]]; then
    local aab_dest="$dest_root/bundle/${EFFECTIVE_FLAVOR:-default}/$BUILD_TYPE"
    mkdir -p "$aab_dest" >/dev/null 2>&1 || true
    if compgen -G "$bundle_src/*.aab" > /dev/null; then
      start_step "Mirror AAB outputs"
      if [[ "$DRY_RUN" == true ]]; then echo "+ cp -a '$bundle_src/'*.aab '$aab_dest/'"; else cp -a "$bundle_src"/*.aab "$aab_dest/" 2>/dev/null || true; fi
      info "AAB(s) copied to: $aab_dest"; copied=true
    fi
  fi
  if [[ "$copied" != true ]]; then info "No outputs to mirror yet."; fi
}

wait_for_boot() {
  info "Waiting for emulator to boot..."
  adb wait-for-device
  local boot_completed="0"; local retries=120
  until [[ "$boot_completed" == "1" || $retries -le 0 ]]; do boot_completed="$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" || true; sleep 2; ((retries--)); done
  if [[ "$boot_completed" != "1" ]]; then err "Emulator failed to boot in time."; exit 4; fi
  info "Emulator booted."
}

ensure_avd() {
  local name="$1"
  if avdmanager list avd | grep -q "Name: $name"; then return 0; fi
  if [[ "$CREATE_AVD" == true ]]; then
    start_step "Creating AVD '$name' ($SYSTEM_IMAGE)"
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ sdkmanager --install \"$SYSTEM_IMAGE\""
      echo "+ echo 'no' | avdmanager create avd -n \"$name\" -k \"$SYSTEM_IMAGE\" --device pixel --force"
    else
      sdkmanager --install "$SYSTEM_IMAGE" >/dev/null || true
      echo "no" | avdmanager create avd -n "$name" -k "$SYSTEM_IMAGE" --device "pixel" --force
    fi
  else
    err "AVD '$name' not found. Run: $0 emulator-create --avd $name"
    exit 5
  fi
}

start_emulator() {
  local name="$1"; ensure_android_tools; ensure_avd "$name"
  if emulator -list-avds | grep -qx "$name"; then
    start_step "Starting emulator '$name'"
    if [[ "$DRY_RUN" == true ]]; then echo "+ emulator -avd \"$name\" -netdelay none -netspeed full &"; else nohup emulator -avd "$name" -netdelay none -netspeed full >/dev/null 2>&1 & fi
    sleep 3; wait_for_boot
  else
    err "AVD '$name' not available."; exit 6
  fi
}

get_package_name_from_apk() {
  local apk="$1" pkg=""
  if command -v aapt >/dev/null 2>&1; then pkg=$(aapt dump badging "$apk" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -n1 || true); fi
  if [[ -z "$pkg" ]] && command -v apkanalyzer >/dev/null 2>&1; then pkg=$(apkanalyzer manifest application-id "$apk" 2>/dev/null || true); fi
  [[ -n "$pkg" ]] && echo "$pkg"
}

launch_installed_app() {
  local apk="$1" pkg
  pkg="$(get_package_name_from_apk "$apk" || true)"
  if [[ -z "$pkg" ]]; then warn "Could not determine applicationId from APK. Skipping auto-launch."; return 0; fi
  start_step "Launch app: $pkg"
  if [[ "$DRY_RUN" == true ]]; then echo "+ adb shell monkey -p \"$pkg\" -c android.intent.category.LAUNCHER 1"; else adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1; fi
}

devices_available() { adb devices | awk 'NR>1 && $2=="device" {print $1}'; }

# ---------- High-level flows ----------
run_assemble() {
  validate_flavor "$FLAVOR"
  local cmd
  cmd="$(flutter_build_flags apk)"
  start_step "Flutter build: $cmd"
  if [[ "$USE_DOCKER" == true ]]; then
    docker_run_flutter "$cmd"
  else
    ensure_flutter_host
    run_in_project "flutter pub get && $cmd"
  fi
  copy_build_outputs
  info "APK output: build/app/outputs/flutter-apk/"
}

run_bundle() {
  validate_flavor "$FLAVOR"
  local cmd
  cmd="$(flutter_build_flags appbundle)"
  start_step "Flutter build: $cmd"
  if [[ "$USE_DOCKER" == true ]]; then
    docker_run_flutter "$cmd"
  else
    ensure_flutter_host
    run_in_project "flutter pub get && $cmd"
  fi
  copy_build_outputs
  info "AAB output: build/app/outputs/bundle/"
}

run_install() {
  start_step "Ensure Android tools"
  ensure_android_tools
  if [[ -z "$(devices_available)" ]]; then
    info "No devices found. Attempting to start emulator '$AVD_NAME'..."; start_emulator "$AVD_NAME"
  fi
  run_assemble
  local apk
  apk="$(find_flutter_apk)"
  start_step "adb install: $apk"
  if [[ "$DRY_RUN" == true ]]; then echo "+ adb install -r \"$apk\""; else adb install -r "$apk"; fi
  launch_installed_app "$apk"
}

doctor() {
  start_step "Doctor: Flutter + Android"
  if [[ "$USE_DOCKER" == true ]]; then
    info "Docker mode: will verify via container commands"
  else
    if command -v flutter >/dev/null 2>&1; then info "flutter available: $(flutter --version 2>&1 | head -n1)"; else warn "flutter not found on PATH"; fi
    local root; root="$(sdk_root || true)"
    if [[ -n "$root" ]]; then info "ANDROID_SDK_ROOT: $root"; else warn "ANDROID_SDK_ROOT/ANDROID_HOME not set"; fi
    for c in adb avdmanager emulator; do if command -v "$c" >/dev/null 2>&1; then info "$c available"; else warn "$c not on PATH"; fi; done
  fi
  start_step "Detected Android config"
  local sdk bt
  sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"
  info "compileSdk=$sdk buildTools=$bt"
}

case "$ACTION" in
  assemble)
    preflight; run_assemble ;;
  install)
    preflight; run_install ;;
  bundle)
    preflight; run_bundle ;;
  clean)
    preflight; start_step "flutter clean"; if [[ "$USE_DOCKER" == true ]]; then docker_run_flutter "flutter clean"; else run_in_project "flutter clean"; fi ;;
  emulator-create)
    preflight; CREATE_AVD=true; start_step "Ensure Android tools"; ensure_android_tools; ensure_avd "$AVD_NAME"; info "AVD '$AVD_NAME' is ready." ;;
  emulator-start)
    preflight; start_emulator "$AVD_NAME" ;;
  doctor)
    preflight; doctor ;;
  *) err "Unknown action: $ACTION"; usage; exit 2;;
esac

info "DONE: Action '$ACTION' completed."
