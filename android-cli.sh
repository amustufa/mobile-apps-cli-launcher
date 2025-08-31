#!/usr/bin/env bash

set -euo pipefail
set -E

# Android CLI helper for building and running this project without Android Studio.
#
# Quick examples:
#   ./android-cli.sh assemble -f dev -t debug
#   ./android-cli.sh install  -f dev -t debug --avd emu-api32 --create-avd
#   ./android-cli.sh bundle   -f prod -t release
#   ./android-cli.sh emulator-create --avd emu-api32
#   ./android-cli.sh emulator-start  --avd emu-api32

PROJECT_DIR=""
GRADLEW=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_NAME=""
PROJECT_BASE_DIR=""
LOGS_DIR=""
WORKSPACE_DIR=""

ACTION="install"         # assemble | install | bundle | clean | emulator-create | emulator-start | doctor
FLAVOR="dev"             # dev | staging | prod (optional if project has no flavors)
EFFECTIVE_FLAVOR=""
BUILD_TYPE="debug"       # debug | release
AVD_NAME="emu-api32" # default emulator name
CREATE_AVD=false
VERBOSE=false
LOG_FILE=""
USE_DOCKER=false
DOCKER_IMAGE=""
DOCKER_REBUILD=false
SYSTEM_IMAGE="system-images;android-32;google_apis;x86_64"
DRY_RUN=false

usage() {
  cat <<EOF
Usage: $0 <action> [options]

Actions:
  assemble            Build APK for given flavor/type
  install             Build and install on a connected/emulated device
  bundle              Build AAB for given flavor/type (release recommended)
  clean               Clean Gradle build
  emulator-create     Create an AVD named via --avd
  emulator-start      Start the given AVD and wait until boot completes
  doctor              Diagnose environment, print fixes, make no changes

Options:
  -p, --project-dir <path>  Project root directory (required)
  -f, --flavor <name>       Product flavor (dev|staging|prod). Default: dev
  -t, --type <name>         Build type (debug|release). Default: debug
  -n, --avd <name>          AVD name for emulator actions. Default: emu-api32
      --create-avd          Create AVD automatically if missing (for install)
      --java11 <path>       Path to JDK 11 home to use for Gradle
  -v, --verbose             Enable bash xtrace and detailed logging
      --log-file <path>     Write logs to this file (default: ./android-cli.log)
      --docker              Build inside Docker and export artifacts
      --docker-image <name> Use this Docker image instead of auto-building
      --docker-rebuild      Force rebuild the Docker image
      --system-image <id>   Android system image for AVD creation
      --dry-run             Print actions/commands without executing
  -h, --help                Show this help

Examples:
  $0 assemble --project-dir /path/to/project -f dev -t debug
  $0 install  --project-dir /path/to/project -f dev -t debug --avd emu-api32 --create-avd
  $0 bundle   --project-dir /path/to/project -f prod -t release
  $0 emulator-create --project-dir /path/to/project --avd emu-api32
  $0 emulator-start  --project-dir /path/to/project --avd emu-api32
EOF
}

if [[ $# -lt 1 ]]; then
  usage
  exit 1
fi

ACTION="$1"; shift || true

JAVA11_HOME_OVERRIDE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -p|--project-dir) PROJECT_DIR="$2"; shift 2;;
    -f|--flavor) FLAVOR="$2"; shift 2;;
    -t|--type) BUILD_TYPE="$2"; shift 2;;
    -n|--avd) AVD_NAME="$2"; shift 2;;
    --create-avd) CREATE_AVD=true; shift;;
    --java11) JAVA11_HOME_OVERRIDE="$2"; shift 2;;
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

# Initialize Gradle wrapper path now that project dir is known
GRADLEW="$PROJECT_DIR/gradlew"
if [[ ! -x "$GRADLEW" ]]; then
  echo "[ERR] gradlew not found or not executable in $PROJECT_DIR" >&2
  exit 1
fi

# Derive project-scoped directories under the script directory
PROJECT_NAME="$(basename "$PROJECT_DIR")"
PROJECT_BASE_DIR="$SCRIPT_DIR/.projects/$PROJECT_NAME"

# Pick writable logs/workspace locations, fallback to user-suffixed paths if needed
LOGS_DIR="$PROJECT_BASE_DIR/logs"
WORKSPACE_DIR="$PROJECT_BASE_DIR/workspace"
OUTPUTS_DIR="$PROJECT_BASE_DIR/outputs"

ensure_writable_dir() {
  local dir="$1"; shift
  # Create if missing
  mkdir -p "$dir" >/dev/null 2>&1 || true
  # Check writability
  if [[ -w "$dir" ]]; then
    echo "$dir"
    return 0
  fi
  return 1
}

# Ensure logs dir is writable; if not, use logs-u<uid>
if ! ensure_writable_dir "$LOGS_DIR" >/dev/null; then
  LOGS_DIR="$PROJECT_BASE_DIR/logs-u$(id -u)"
  mkdir -p "$LOGS_DIR" >/dev/null 2>&1 || true
fi

# Ensure workspace dir is writable; if not, use workspace-u<uid>
if ! ensure_writable_dir "$WORKSPACE_DIR" >/dev/null; then
  WORKSPACE_DIR="$PROJECT_BASE_DIR/workspace-u$(id -u)"
  mkdir -p "$WORKSPACE_DIR" >/dev/null 2>&1 || true
fi

# Ensure critical subdirs are writable; if not, switch to a clean user workspace path
ensure_workspace_subdirs() {
  local base="$1"
  mkdir -p "$base/.gradle-cache" "$base/.android-sdk" "$base/.home" >/dev/null 2>&1 || true
  [[ -w "$base/.gradle-cache" && -w "$base/.android-sdk" && -w "$base/.home" ]]
}

WORKSPACE_FALLBACK_USED=false
if ! ensure_workspace_subdirs "$WORKSPACE_DIR"; then
  # Pick a user-scoped alternative workspace path
  alt="$PROJECT_BASE_DIR/workspace-u$(id -u)"
  if [[ -e "$alt" ]] && [[ ! -w "$alt" ]]; then
    alt="$alt-$(date +%s)"
  fi
  mkdir -p "$alt" >/dev/null 2>&1 || true
  if ensure_workspace_subdirs "$alt"; then
    WORKSPACE_DIR="$alt"
    WORKSPACE_FALLBACK_USED=true
  fi
fi

# If the user did not override the log file path, generate a timestamped log file name under script-scoped logs dir
if [[ -z "$LOG_FILE" ]]; then
  NOW_TS="$(date +%Y%m%d-%H%M%S)"
  LOG_FILE="$LOGS_DIR/android-cli-$NOW_TS.log"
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

# Command helpers for dry-run
run_cmd() {
  if [[ "$DRY_RUN" == true ]]; then
    echo "+ $*"
  else
    "$@"
  fi
}

run_sh() {
  if [[ "$DRY_RUN" == true ]]; then
    echo "+ $*"
  else
    bash -lc "$*"
  fi
}

# Initialize logging to file (tee)
{
  mkdir -p "$(dirname "$LOG_FILE")" || true
} >/dev/null 2>&1

# Stamp a session header in the log
echo >> "$LOG_FILE"
log "=== android-cli.sh session start (action=$ACTION flavor=$FLAVOR type=$BUILD_TYPE avd=$AVD_NAME) ===" >> "$LOG_FILE"

# Tee all subsequent output to the logfile
exec > >(tee -a "$LOG_FILE") 2>&1

if [[ "$VERBOSE" == true ]]; then
  set -x
fi

trap 'err "Script failed (line $LINENO). See $LOG_FILE for details."' ERR

# --------------- Preflight checks ---------------
preflight() {
  start_step "Preflight checks"
  info "Project root: $PROJECT_DIR"
  info "Workspace: $WORKSPACE_DIR"
  info "Logs dir: $LOGS_DIR"
  info "Outputs dir: $OUTPUTS_DIR"
  if [[ "$WORKSPACE_FALLBACK_USED" == true ]]; then
    warn "Using fallback workspace due to permissions on the default path."
  fi
  info "Action: $ACTION, Flavor: $FLAVOR, Type: $BUILD_TYPE, Docker: $USE_DOCKER"
  # Resolve flavor early so we don't enforce invalid flavors
  EFFECTIVE_FLAVOR="$FLAVOR"; validate_flavor "$FLAVOR" || true

  if [[ "$USE_DOCKER" == true ]]; then
    if [[ "$DRY_RUN" == true ]]; then
      info "Would check Docker availability"
    else
      docker_require
      docker version >/dev/null || err "Docker engine not responding"
    fi
    local sdk bt jdk base tag
    sdk="$(detect_compile_sdk)"
    bt="$(desired_build_tools_version "$sdk")"
    jdk="$(required_jdk_for_agp)"
    base="$(base_image_for_jdk "$jdk")"
    tag="${DOCKER_IMAGE:-$(docker_image_tag)}"
    info "Detected: AGP $(agp_version), JDK $jdk (base=$base), compileSdk $sdk, buildTools $bt, image $tag"
  else
    # Host build: ensure gradlew + Java + Android tools
    if [[ ! -x "$GRADLEW" ]]; then err "gradlew missing or not executable"; exit 1; fi
    local major required
    required="$(required_jdk_for_agp)"
    major="$(current_java_major)"
    if [[ "$major" != "$required" ]]; then
      warn "Host Java $major detected; AGP needs JDK $required. Script will attempt auto-fixes during build."
    else
      info "Host Java $major matches required JDK $required"
    fi
    ensure_android_tools || true
  fi
}

# --------------- Doctor diagnostics ---------------
doctor() {
  start_step "Doctor: Java/Gradle"
  if [[ ! -x "$GRADLEW" ]]; then
    err "gradlew missing or not executable"
  else
    info "gradlew present"
  fi
  local req jcur j11
  req="$(required_jdk_for_agp)"; jcur="$(current_java_major)"; j11="$(find_java11_home || true)"
  info "AGP $(agp_version) requires JDK $req; current Java=$jcur"
  if [[ "$jcur" != "$req" ]]; then
    if [[ -n "$j11" ]]; then
      warn "Recommend using JDK $req at $j11 (script will auto-switch when possible)"
    else
      warn "JDK $req not auto-detected; host build may fail. Use --docker or set JAVA_HOME accordingly."
      warn "Hint: ./android-cli-setup.sh --java11"
    fi
  fi

  start_step "Doctor: Android SDK on host"
  local root
  root="$(sdk_root || true)"
  if [[ -z "$root" ]]; then
    warn "ANDROID_SDK_ROOT/ANDROID_HOME not set. Set one to your SDK path."
    warn "Hint: ./android-cli-setup.sh --with-android-sdk --sdk-root \"$HOME/Android\""
  else
    info "ANDROID SDK root: $root"
    local need=("$root/platform-tools" "$root/cmdline-tools/latest/bin" "$root/emulator")
    for p in "${need[@]}"; do
      if [[ -d "$p" ]]; then info "OK: $p"; else warn "Missing dir: $p"; fi
    done
    if command -v sdkmanager >/dev/null 2>&1; then info "sdkmanager available"; else warn "sdkmanager not on PATH"; fi
    if command -v adb >/dev/null 2>&1; then info "adb available"; else warn "adb not on PATH"; fi
    if command -v avdmanager >/dev/null 2>&1; then info "avdmanager available"; else warn "avdmanager not on PATH"; fi
    if command -v emulator >/dev/null 2>&1; then info "emulator available"; else warn "emulator not on PATH"; fi
  fi

  start_step "Doctor: ~/.android writable"
  if [[ -z "${HOME:-}" ]]; then
    warn "HOME not set; some tools expect ~/.android. Set HOME or ensure write access."
  else
    if [[ ! -d "$HOME/.android" ]]; then
      warn "~/.android does not exist; tools will create it on first run."
    fi
    if [[ -d "$HOME" ]] && [[ ! -w "$HOME" ]]; then
      warn "HOME ($HOME) is not writable; AGP analytics may fail."
    fi
  fi

  start_step "Doctor: Flavors and build types"
  local flavors
  flavors=$(detect_flavors | tr '\n' ' ' || true)
  info "Flavors: ${flavors:-unknown}"
  info "Build types: debug release"

  start_step "Doctor: Docker build environment"
  if command -v docker >/dev/null 2>&1; then
    info "Docker available"
    local sdk bt jdk base tag
    sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"; jdk="$(required_jdk_for_agp)"; base="$(base_image_for_jdk "$jdk")"; tag="$(docker_image_tag)"
    info "Planned image: $tag (base=$base, compileSdk=$sdk, buildTools=$bt)"
    if docker image inspect "$tag" >/dev/null 2>&1; then info "Image exists: $tag"; else warn "Image not built yet (will auto-build)"; fi
    if [[ -n "${HTTP_PROXY:-}" || -n "${HTTPS_PROXY:-}" ]]; then info "Proxy env detected; will pass through to docker"; fi
    local os
    os="$(detect_os)"
    if [[ "$os" == linux ]]; then
      if ! id -nG "$USER" 2>/dev/null | grep -q '\bdocker\b'; then
        warn "User '$USER' not in docker group; you may need sudo or re-login after adding."
      fi
    fi
  else
    warn "Docker not installed/available"
    warn "Hint (macOS): ./android-cli-setup.sh   | Hint (Ubuntu): ./android-cli-setup.sh"
  fi

  start_step "Doctor: AVD '$AVD_NAME'"
  if command -v avdmanager >/dev/null 2>&1; then
    if avdmanager list avd | grep -q "Name: $AVD_NAME"; then
      info "AVD exists"
    else
      warn "AVD missing; will create with system image: $SYSTEM_IMAGE"
      info "Create it with: ./android-cli.sh emulator-create --avd $AVD_NAME --system-image \"$SYSTEM_IMAGE\""
    fi
  else
    warn "avdmanager not available to verify AVDs"
  fi
  # Check that system image directory exists under SDK root (best-effort)
  if [[ -n "$root" ]]; then
    local sysdir
    sysdir="$root/$(echo "$SYSTEM_IMAGE" | sed 's/;/\//g')"
    if [[ -d "$sysdir" ]]; then info "System image present: $sysdir"; else warn "System image not found locally: $sysdir"; fi
  fi

  start_step "Doctor: Release signing"
  if grep -q "signingConfigs\s*{\s*release" "$PROJECT_DIR/app/signing.gradle" 2>/dev/null; then
    local kstore
    kstore=$(sed -n 's/^\s*storeFile\s*file(\x27\(.*\)\x27).*$/\1/p' "$PROJECT_DIR/app/signing.gradle" | head -n1)
    if [[ -n "$kstore" ]]; then
      if [[ -f "$PROJECT_DIR/app/$kstore" ]]; then info "Keystore present: app/$kstore"; else warn "Missing keystore: app/$kstore"; fi
    else
      info "Release signing configured but keystore path not parsed"
    fi
  else
    info "Release signing: debug only or external config"
  fi

  info "Doctor completed. Use --dry-run with an action to preview exact commands."

  start_step "Doctor: Auto-launch tools"
  if command -v apkanalyzer >/dev/null 2>&1 || command -v aapt >/dev/null 2>&1; then
    info "apkanalyzer/aapt available for package/activity detection"
  else
    if command -v docker >/dev/null 2>&1; then
      info "apkanalyzer/aapt not on host; will fallback to Docker tools when needed"
    else
      warn "apkanalyzer/aapt not found; auto-launch may not work"
      warn "Hint: ./android-cli-setup.sh --with-android-sdk --sdk-root \"$HOME/Android\""
    fi
  fi
}

cap() { local s="$1"; echo "${s^}"; }

TASK_SUFFIX="$(cap "$FLAVOR")$(cap "$BUILD_TYPE")" # e.g. DevDebug (may be unused if EFFECTIVE_FLAVOR is empty)
ASSEMBLE_TASK="assemble$TASK_SUFFIX"
INSTALL_TASK="install$TASK_SUFFIX"
BUNDLE_TASK="bundle$(cap "$FLAVOR")$(cap "$BUILD_TYPE")" # e.g. bundleProdRelease

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    err "Missing command: $1. Ensure your PATH includes Android SDK tools."
    exit 3
  fi
}

sdk_root() {
  if [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then echo "$ANDROID_SDK_ROOT"; return; fi
  if [[ -n "${ANDROID_HOME:-}" ]]; then echo "$ANDROID_HOME"; return; fi
  echo ""; return 1
}

ensure_android_tools() {
  local root
  root="$(sdk_root || true)"
  if [[ -z "$root" ]]; then
    warn "ANDROID_SDK_ROOT/ANDROID_HOME not set. SDK tools may not be found."
  fi
  # Opportunistically add common SDK tool locations to PATH based on detected root
  if [[ -n "$root" ]]; then
    local add_paths=(
      "$root/platform-tools"
      "$root/cmdline-tools/latest/bin"
      "$root/cmdline-tools/bin"
      "$root/emulator"
      "$root/tools/bin" # legacy
    )
    for p in "${add_paths[@]}"; do
      if [[ -d "$p" ]] && [[ ":$PATH:" != *":$p:"* ]]; then
        PATH="$p:$PATH"
      fi
    done
  fi
  # These will fail fast with helpful messages if PATH isn't set up.
  if [[ "$DRY_RUN" == true ]]; then
    info "Would verify presence of sdkmanager, adb, avdmanager, emulator"
  else
    require_cmd sdkmanager
    require_cmd adb
    require_cmd avdmanager
    require_cmd emulator
  fi
}

# Prefer Java 11 for AGP 7.2.x
build_java_args() {
  local java_bin java_ver_major detected_java_home="" chosen_java_home=""
  java_bin="$(command -v java || true)"
  if [[ -n "$JAVA11_HOME_OVERRIDE" ]]; then
    chosen_java_home="$JAVA11_HOME_OVERRIDE"
  else
    if [[ -n "${JAVA_HOME:-}" ]]; then detected_java_home="$JAVA_HOME"; fi
    if [[ -n "$java_bin" ]]; then
      # Parse java version major
      java_ver_major=$(java -version 2>&1 | awk -F'[._"]' '/version/ {print $2}' | awk -F. '{print $1}') || true
    else
      java_ver_major=""
    fi
    if [[ "$java_ver_major" != "11" ]]; then
      # Try common Linux JDK 11 locations
      for d in /usr/lib/jvm/java-11* /Library/Java/JavaVirtualMachines/jdk-11*.jdk/Contents/Home; do
        if [[ -d "$d" ]]; then chosen_java_home="$d"; break; fi
      done
    fi
  fi

  if [[ -n "$chosen_java_home" ]]; then
    echo "-Dorg.gradle.java.home=$chosen_java_home"
  else
    if [[ "${java_ver_major:-}" != "11" ]]; then
      warn "Java 11 is recommended (detected: ${java_ver_major:-unknown})."
      warn "Set --java11 <path> or JAVA_HOME to a JDK 11 install if you hit Gradle errors."
    fi
    echo ""  # no override
  fi
}

gradle() {
  local java_arg
  java_arg="$(build_java_args)"
  if [[ -n "$java_arg" ]]; then
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ (cd '$PROJECT_DIR' && $GRADLEW $* -Dorg.gradle.daemon=true $java_arg)"
    else
      (cd "$PROJECT_DIR" && "$GRADLEW" "$@" -Dorg.gradle.daemon=true "$java_arg")
    fi
  else
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ (cd '$PROJECT_DIR' && $GRADLEW $* -Dorg.gradle.daemon=true)"
    else
      (cd "$PROJECT_DIR" && "$GRADLEW" "$@" -Dorg.gradle.daemon=true)
    fi
  fi
}

# Determine current Java major version (e.g., 11, 17, 21)
current_java_major() {
  local v
  v=$(java -version 2>&1 | awk -F'[._"]' '/version/ {print $2}') || true
  [[ -n "$v" ]] && echo "$v" || echo "unknown"
}

# Try to locate a JDK 11 install
find_java11_home() {
  local candidates=(
    "/usr/lib/jvm/java-11-openjdk-amd64"
    "/usr/lib/jvm/java-11-openjdk"
    "/usr/lib/jvm/adoptopenjdk-11*"
    "$HOME/.sdkman/candidates/java/11.*"
    "/Library/Java/JavaVirtualMachines/jdk-11*.jdk/Contents/Home"
  )
  local d
  for d in "${candidates[@]}"; do
    for m in $d; do
      if [[ -d "$m" ]]; then echo "$m"; return 0; fi
    done
  done
  return 1
}

# JPMS flags to open/export internals for KAPT under JDK >= 17
modularity_flags() {
  cat <<'EOF'
--add-exports=jdk.compiler/com.sun.tools.javac.api=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.code=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.comp=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.file=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.main=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.model=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.parser=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.processing=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.tree=ALL-UNNAMED
--add-exports=jdk.compiler/com.sun.tools.javac.util=ALL-UNNAMED
--add-opens=jdk.compiler/com.sun.tools.javac.api=ALL-UNNAMED
EOF
}

# Read default org.gradle.jvmargs from gradle.properties if present
default_gradle_jvmargs() {
  local f="$PROJECT_DIR/gradle.properties"
  if [[ -f "$f" ]] && grep -q '^org.gradle.jvmargs=' "$f"; then
    sed -n 's/^org\.gradle\.jvmargs=//p' "$f"
  else
    echo "-Xmx2048m -Dfile.encoding=UTF-8"
  fi
}

# Run a Gradle task with resilience: if kapt+JDK error occurs, retry with JDK 11 or JPMS flags
run_gradle_task() {
  local task="$1"
  local java_arg
  local exit_code=0

  start_step "Gradle: $task"
  gradle "$task" || exit_code=$?
  if [[ "$DRY_RUN" == true ]]; then return 0; fi
  if [[ $exit_code -eq 0 ]]; then return 0; fi

  warn "Gradle task failed (exit=$exit_code). Inspecting logs for common issues..."
  if grep -q "kaptGenerateStubs" "$LOG_FILE" && grep -q "does not export com.sun.tools.javac.main" "$LOG_FILE"; then
    warn "Detected KAPT + JDK modules error. Attempting automatic fixes..."
    local major
    major=$(current_java_major)
    if [[ "$major" != "11" ]]; then
      local j11
      j11="$(find_java11_home || true)"
      if [[ -n "$j11" ]]; then
        start_step "Retry with JDK 11 at $j11"
        run_cmd "$GRADLEW" "$task" -Dorg.gradle.daemon=true -Dorg.gradle.java.home="$j11" && return 0 || true
      fi
      warn "JDK 11 not found. Retrying with JPMS export flags on current JDK ($major)."
      local flags
      flags="$(default_gradle_jvmargs) $(modularity_flags | tr '\n' ' ')"
      start_step "Retry with JPMS flags"
      run_cmd "$GRADLEW" "$task" -Dorg.gradle.daemon=true -Dorg.gradle.jvmargs="$flags" && return 0 || true
    else
      warn "Already on JDK 11 but kapt failed; will retry once."
      start_step "Retry on JDK 11"
      gradle "$task" && return 0 || true
    fi
  fi

  err "Gradle task '$task' failed. See $LOG_FILE for details."
  return $exit_code
}

wait_for_boot() {
  info "Waiting for emulator to boot..."
  adb wait-for-device
  local boot_completed="0"
  local retries=120
  until [[ "$boot_completed" == "1" || $retries -le 0 ]]; do
    boot_completed="$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" || true
    sleep 2
    ((retries--))
  done
  if [[ "$boot_completed" != "1" ]]; then
    err "Emulator failed to boot in time."
    exit 4
  fi
  info "Emulator booted."
}

ensure_avd() {
  local name="$1"
  if avdmanager list avd | grep -q "Name: $name"; then
    return 0
  fi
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
  local name="$1"
  ensure_android_tools
  ensure_avd "$name"
  if emulator -list-avds | grep -qx "$name"; then
    start_step "Starting emulator '$name'"
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ emulator -avd \"$name\" -netdelay none -netspeed full &"
    else
      nohup emulator -avd "$name" -netdelay none -netspeed full >/dev/null 2>&1 &
    fi
    # Give the emulator process a moment to spin up before waiting
    sleep 3
    wait_for_boot
  else
    err "AVD '$name' not available."
    exit 6
  fi
}

devices_available() {
  adb devices | awk 'NR>1 && $2=="device" {print $1}'
}

# ---------- Project metadata parsing ----------
agp_version() { # e.g., 7.2.2
  local v
  v=$(grep -oE "com\\.android\\.tools\\.build:gradle:[0-9]+\\.[0-9]+\\.[0-9]+" "$PROJECT_DIR/build.gradle" | head -n1 | sed 's/.*gradle://') || true
  [[ -n "$v" ]] && echo "$v" || echo "unknown"
}

agp_major() {
  local v m
  v="$(agp_version)"; m=$(echo "$v" | awk -F. '{print $1}') || true
  [[ -n "$m" ]] && echo "$m" || echo "0"
}

required_jdk_for_agp() {
  local major
  major=$(agp_major)
  if [[ "$major" -ge 8 ]]; then echo 17; elif [[ "$major" -ge 7 ]]; then echo 11; else echo 8; fi
}

detect_compile_sdk() {
  local v
  v=$(grep -R "^[[:space:]]*compileSdk[[:space:]]\+" "$PROJECT_DIR/app/build.gradle" | head -n1 | awk '{print $2}') || true
  [[ -n "$v" ]] && echo "$v" || echo "32"
}

build_tools_for_sdk() {
  local sdk="$1"
  case "$sdk" in
    34) echo "34.0.0" ;;
    33) echo "33.0.2" ;;
    32) echo "32.0.0" ;;
    *) echo "${sdk}.0.0" ;;
  esac
}

# Detect explicit buildToolsVersion set in any Gradle build file.
# Returns highest version found, or empty if none.
detect_build_tools_version() {
  local versions
  versions=$(grep -R --include='*.gradle*' -E "buildToolsVersion\s*[= ]\s*['\"][0-9]+\.[0-9]+\.[0-9]+['\"]" "$PROJECT_DIR" 2>/dev/null \
    | sed -E "s/.*buildToolsVersion\s*[= ]\s*['\"]([0-9.]+)['\"].*/\1/" \
    | sort -u -V) || true
  if [[ -n "$versions" ]]; then
    echo "$versions" | tail -n1
    return 0
  fi
  return 1
}

# Choose build tools version to use: explicit detection or fallback from compileSdk
desired_build_tools_version() {
  local sdk="$1"
  local det
  det="$(detect_build_tools_version || true)"
  if [[ -n "$det" ]]; then
    echo "$det"
  else
    build_tools_for_sdk "$sdk"
  fi
}

# We use JDK 17 as the container base to satisfy modern cmdline-tools (sdkmanager).
# Gradle is forced to use JDK 11 for AGP 7.x via -Dorg.gradle.java.home.
base_image_for_jdk() {
  echo "openjdk:17-jdk-slim"
}

detect_flavors() {
  local out="" cg ck
  cg="$PROJECT_DIR/app/build.gradle"
  ck="$PROJECT_DIR/app/build.gradle.kts"
  # Legacy custom file in this repo
  if [[ -f "$PROJECT_DIR/app/buildflavors.gradle" ]]; then
    out+=$(sed -n '/productFlavors\s*{/,/}/p' "$PROJECT_DIR/app/buildflavors.gradle" | sed -n 's/^\s*\([A-Za-z0-9_][A-Za-z0-9_]*\)\s*{.*$/\1/p')$'\n'
  fi
  if [[ -f "$cg" ]]; then
    out+=$(sed -n '/productFlavors\s*{/,/}/p' "$cg" | sed -n 's/^\s*\([A-Za-z0-9_][A-Za-z0-9_]*\)\s*{.*$/\1/p')$'\n'
  fi
  if [[ -f "$ck" ]]; then
    local content
    content=$(sed -n '/productFlavors\s*{/,/}/p' "$ck" 2>/dev/null || true)
    out+=$(echo "$content" | sed -n 's/.*\bcreate("\([^"]\+\)").*/\1/p')$'\n'
    out+=$(echo "$content" | sed -n 's/.*\bmaybeCreate("\([^"]\+\)").*/\1/p')$'\n'
    out+=$(echo "$content" | sed -n 's/.*\bregister("\([^"]\+\)").*/\1/p')$'\n'
  fi
  echo "$out" | sed '/^\s*$/d' | sort -u
}

validate_flavor() {
  local f="$1"
  [[ -z "$f" ]] && { EFFECTIVE_FLAVOR=""; return 0; }
  local flavors; flavors="$(detect_flavors || true)"
  if [[ -z "$flavors" ]]; then
    warn "Flavor '$f' specified but no productFlavors found in Gradle files; proceeding without a flavor."
    EFFECTIVE_FLAVOR=""
    return 0
  fi
  if echo "$flavors" | tr ' ' '\n' | grep -qx "$f"; then
    EFFECTIVE_FLAVOR="$f"; return 0
  fi
  warn "Flavor '$f' not found (available: $(echo "$flavors" | tr '\n' ' ')). Proceeding without a flavor."
  EFFECTIVE_FLAVOR=""
  return 0
}

# ---------- Docker helpers ----------
docker_require() {
  require_cmd docker
}

docker_image_tag() {
  local sdk jdk agp bt proj
  sdk="$(detect_compile_sdk)"
  jdk="$(required_jdk_for_agp)"
  agp="$(agp_version)"
  bt="$(desired_build_tools_version "$sdk")"
  proj="$(echo "$PROJECT_NAME" | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9._-]/-/g')"
  [[ -z "$proj" ]] && proj="android-project"
  echo "${proj}-android-build:agp${agp}-sdk${sdk}-bt${bt}-jdk${jdk}"
}

docker_build_image() {
  docker_require
  local sdk bt jdk base img df http_proxy https_proxy no_proxy
  sdk="$(detect_compile_sdk)"
  bt="$(desired_build_tools_version "$sdk")"
  jdk="$(required_jdk_for_agp)"
  base="$(base_image_for_jdk "$jdk")"
  img="${DOCKER_IMAGE:-$(docker_image_tag)}"
  http_proxy=${HTTP_PROXY:-}
  https_proxy=${HTTPS_PROXY:-}
  no_proxy=${NO_PROXY:-}

  if [[ "$DOCKER_REBUILD" != true ]] && docker image inspect "$img" >/dev/null 2>&1; then
    info "Using existing Docker image: $img"
    echo "$img"
    return 0
  fi

  # Print build step to stderr so stdout stays clean for command substitution
  start_step "Building Docker image $img (base=$base, sdk=$sdk, build-tools=$bt)" 1>&2
  local df_file
  df_file=$(mktemp)
  cat > "$df_file" <<'DOCKERFILE'
ARG BASE_IMAGE=openjdk:17-jdk-slim
FROM ${BASE_IMAGE}

ARG HTTP_PROXY
ARG HTTPS_PROXY
ARG NO_PROXY
ENV http_proxy=$HTTP_PROXY \
    https_proxy=$HTTPS_PROXY \
    no_proxy=$NO_PROXY

ENV ANDROID_SDK_ROOT=/opt/android-sdk \
    DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
      curl unzip ca-certificates git \
      openjdk-11-jdk \
    && rm -rf /var/lib/apt/lists/*

# Install Android commandline-tools (place inner 'cmdline-tools' folder at .../latest)
ARG CMDLINE_TOOLS_URL=https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
RUN mkdir -p ${ANDROID_SDK_ROOT}/cmdline-tools \
    && curl -fsSL "$CMDLINE_TOOLS_URL" -o /tmp/cmdline-tools.zip \
    && unzip -q /tmp/cmdline-tools.zip -d ${ANDROID_SDK_ROOT}/cmdline-tools \
    && mv ${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools ${ANDROID_SDK_ROOT}/cmdline-tools/latest \
    && rm /tmp/cmdline-tools.zip

ENV PATH=${PATH}:${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin:${ANDROID_SDK_ROOT}/platform-tools

ARG COMPILE_SDK=32
ARG BUILD_TOOLS=32.0.0
RUN yes | sdkmanager --sdk_root=${ANDROID_SDK_ROOT} --licenses
RUN sdkmanager --sdk_root=${ANDROID_SDK_ROOT} \
      "platform-tools" \
      "platforms;android-${COMPILE_SDK}" \
      "build-tools;${BUILD_TOOLS}"
DOCKERFILE

  # Persist a copy of the generated Dockerfile for troubleshooting
  mkdir -p "$PROJECT_BASE_DIR/generated" >/dev/null 2>&1 || true
  local safe_tag
  safe_tag=$(echo "$img" | sed 's/[^A-Za-z0-9._-]/-/g')
  cp "$df_file" "$PROJECT_BASE_DIR/generated/Dockerfile.$safe_tag" 2>/dev/null || true
  cp "$df_file" "$PROJECT_BASE_DIR/generated/Dockerfile.latest" 2>/dev/null || true

  local build_args=(
    --build-arg "BASE_IMAGE=$base"
    --build-arg "COMPILE_SDK=$sdk"
    --build-arg "BUILD_TOOLS=$bt"
  )
  if [[ -n "$http_proxy" ]]; then build_args+=(--build-arg "HTTP_PROXY=$http_proxy"); fi
  if [[ -n "$https_proxy" ]]; then build_args+=(--build-arg "HTTPS_PROXY=$https_proxy"); fi
  if [[ -n "$no_proxy" ]]; then build_args+=(--build-arg "NO_PROXY=$no_proxy"); fi

  # Redirect docker build output to stderr to avoid contaminating stdout
  docker build -f "$df_file" -t "$img" "${build_args[@]}" . 1>&2
  rm -f "$df_file"
  # Only the tag is echoed to stdout
  echo "$img"
}

docker_run_gradle() {
  local task="$1"
  local img
  img="${DOCKER_IMAGE:-$(docker_image_tag)}"
  # Ensure image exists
  if ! docker image inspect "$img" >/dev/null 2>&1 || [[ "$DOCKER_REBUILD" == true ]]; then
    img="$(docker_build_image)"
  else
    info "Using Docker image: $img"
  fi
  mkdir -p "$WORKSPACE_DIR/.gradle-cache" "$WORKSPACE_DIR/.android-sdk"
  local run_env=(
    -e ANDROID_SDK_ROOT=/workspace/.android-sdk
    -e GRADLE_USER_HOME=/workspace/.gradle-cache
    -e HOME=/workspace/.home
  )
  if [[ -n "${HTTP_PROXY:-}" ]]; then run_env+=( -e HTTP_PROXY="${HTTP_PROXY}" -e http_proxy="${HTTP_PROXY}" ); fi
  if [[ -n "${HTTPS_PROXY:-}" ]]; then run_env+=( -e HTTPS_PROXY="${HTTPS_PROXY}" -e https_proxy="${HTTPS_PROXY}" ); fi
  if [[ -n "${NO_PROXY:-}" ]]; then run_env+=( -e NO_PROXY="${NO_PROXY}" -e no_proxy="${NO_PROXY}" ); fi

  start_step "Docker run Gradle: $task"
  if [[ "$DRY_RUN" == true ]]; then
    echo "+ docker run --rm -u $(id -u):$(id -g) -v $PROJECT_DIR:/workspace -v $WORKSPACE_DIR/.gradle-cache:/workspace/.gradle-cache -v $WORKSPACE_DIR/.android-sdk:/workspace/.android-sdk -v $WORKSPACE_DIR/.home:/workspace/.home -w /workspace ${run_env[*]} $img bash -lc \"mkdir -p ~/.android \u0026\u0026 mkdir -p \"\$ANDROID_SDK_ROOT\" \u0026\u0026 \n      if [ -d /opt/android-sdk ] \u0026\u0026 [ ! -d \"\$ANDROID_SDK_ROOT/cmdline-tools\" ]; then cp -a /opt/android-sdk/. \"\$ANDROID_SDK_ROOT/\"; fi \u0026\u0026 \n      export PATH=\"\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$PATH\" \u0026\u0026 \n      ./gradlew $task -Dorg.gradle.daemon=false -Dorg.gradle.java.home=/usr/lib/jvm/java-11-openjdk-amd64\""
  else
    docker run --rm \
      -u "$(id -u):$(id -g)" \
      -v "$PROJECT_DIR":/workspace \
      -v "$WORKSPACE_DIR/.gradle-cache":/workspace/.gradle-cache \
      -v "$WORKSPACE_DIR/.android-sdk":/workspace/.android-sdk \
      -v "$WORKSPACE_DIR/.home":/workspace/.home \
      -w /workspace \
      "${run_env[@]}" \
      "$img" bash -lc "mkdir -p ~/.android && mkdir -p \"\$ANDROID_SDK_ROOT\" && \
        if [ -d /opt/android-sdk ] && [ ! -d \"\$ANDROID_SDK_ROOT/cmdline-tools\" ]; then cp -a /opt/android-sdk/. \"\$ANDROID_SDK_ROOT/\"; fi && \
        export PATH=\"\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$PATH\" && \
        ./gradlew $task -Dorg.gradle.daemon=false -Dorg.gradle.java.home=/usr/lib/jvm/java-11-openjdk-amd64"
  fi
}

# ---------- Gradle task resolution ----------
gradle_task_exists_host() {
  local name="$1"
  # Quiet tasks listing and search for an exact task name at line start (with optional leading spaces)
  "$GRADLEW" -q tasks --all | tr -d '\r' | grep -E -q "(^\s*${name}\\b|^:${name}\\b|^:.*:${name}\\b)"
}

gradle_task_exists_docker() {
  local name="$1"
  local img
  img="${DOCKER_IMAGE:-$(docker_image_tag)}"
  if ! docker image inspect "$img" >/dev/null 2>&1 || [[ "$DOCKER_REBUILD" == true ]]; then
    img="$(docker_build_image)"
  fi
  # Run grep inside the container to avoid capturing large outputs client-side
  docker run --rm \
    -u "$(id -u):$(id -g)" \
    -v "$PROJECT_DIR":/workspace \
    -v "$WORKSPACE_DIR/.gradle-cache":/workspace/.gradle-cache \
    -v "$WORKSPACE_DIR/.android-sdk":/workspace/.android-sdk \
    -v "$WORKSPACE_DIR/.home":/workspace/.home \
    -w /workspace \
    -e ANDROID_SDK_ROOT=/workspace/.android-sdk \
    -e GRADLE_USER_HOME=/workspace/.gradle-cache \
    -e HOME=/workspace/.home \
    "$img" bash -lc "mkdir -p ~/.android; mkdir -p \"\$ANDROID_SDK_ROOT\"; \
      if [ -d /opt/android-sdk ] && [ ! -d \"\$ANDROID_SDK_ROOT/cmdline-tools\" ]; then cp -a /opt/android-sdk/. \"\$ANDROID_SDK_ROOT/\"; fi; \
      export PATH=\"\$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:\$ANDROID_SDK_ROOT/platform-tools:\$PATH\"; \
      ./gradlew -q tasks --all | tr -d '\r' | grep -E -q '(^\s*${name}\\b|^:${name}\\b|^:.*:${name}\\b)'"
}

gradle_task_exists() {
  local name="$1"
  if [[ "$DRY_RUN" == true ]]; then
    # Assume task exists during dry-run to allow previewing commands
    return 0
  fi
  if [[ "$USE_DOCKER" == true ]]; then
    gradle_task_exists_docker "$name"
  else
    gradle_task_exists_host "$name"
  fi
}

resolve_task_name() {
  local base="$1"  # assemble | install | bundle
  local f="$(cap "${EFFECTIVE_FLAVOR}")"
  local t="$(cap "$BUILD_TYPE")"
  local candidates=(
    "${base}${f}${t}"
    "${base}${t}${f}"  # some teams reverse order
    "${base}${f}"
    "${base}${t}"
    "${base}"
  )
  local c
  for c in "${candidates[@]}"; do
    if gradle_task_exists "$c"; then
      echo "$c"
      return 0
    fi
  done
  # Fallback to the most specific conventional name if none matched
  echo "${base}${t}"
}

find_built_apk() {
  local dir_flavor="$PROJECT_DIR/app/build/outputs/apk/${EFFECTIVE_FLAVOR:-}/$BUILD_TYPE"
  local dir_type="$PROJECT_DIR/app/build/outputs/apk/$BUILD_TYPE"
  local apk=""
  if [[ -n "${EFFECTIVE_FLAVOR:-}" && -d "$dir_flavor" ]]; then
    apk=$(ls -t "$dir_flavor"/*.apk 2>/dev/null | head -n1 || true)
  fi
  if [[ -z "$apk" && -d "$dir_type" ]]; then
    apk=$(ls -t "$dir_type"/*.apk 2>/dev/null | head -n1 || true)
  fi
  if [[ -z "$apk" ]]; then
    # Fallback: search under outputs/apk recursively
    apk=$(find "$PROJECT_DIR/app/build/outputs/apk" -type f -name '*.apk' -printf '%T@ %p\n' 2>/dev/null | sort -nr | awk 'NR==1{print $2}') || true
  fi
  if [[ -z "$apk" ]]; then
    err "No APK found after build (looked under flavor+type, type-only, and recursive outputs)."
    exit 8
  fi
  echo "$apk"
}

# Copy build outputs (APK/AAB) into the per-project outputs directory
copy_build_outputs() {
  local dest_root="$OUTPUTS_DIR"
  local apk_src="$PROJECT_DIR/app/build/outputs/apk/$FLAVOR/$BUILD_TYPE"
  local apk_src2="$PROJECT_DIR/app/build/outputs/apk/$BUILD_TYPE"
  local effective_flavor_dir="${EFFECTIVE_FLAVOR:-default}"
  local bundle_src_flavor="$PROJECT_DIR/app/build/outputs/bundle/${EFFECTIVE_FLAVOR}${BUILD_TYPE^}"
  local bundle_src_type="$PROJECT_DIR/app/build/outputs/bundle/$BUILD_TYPE"
  local copied=false
  mkdir -p "$dest_root" >/dev/null 2>&1 || true

  if [[ -n "${EFFECTIVE_FLAVOR:-}" && -d "$apk_src" ]]; then
    local apk_dest="$dest_root/apk/$effective_flavor_dir/$BUILD_TYPE"
    mkdir -p "$apk_dest" >/dev/null 2>&1 || true
    if compgen -G "$apk_src/*.apk" > /dev/null; then
      start_step "Mirror APK outputs"
      if [[ "$DRY_RUN" == true ]]; then
        echo "+ cp -a '$apk_src/'*.apk '$apk_dest/'"
      else
        cp -a "$apk_src"/*.apk "$apk_dest/" 2>/dev/null || true
      fi
      info "APK(s) copied to: $apk_dest"
      copied=true
    fi
  fi
  if [[ -d "$apk_src2" ]]; then
    local apk_dest2="$dest_root/apk/$effective_flavor_dir/$BUILD_TYPE"
    mkdir -p "$apk_dest2" >/dev/null 2>&1 || true
    if compgen -G "$apk_src2/*.apk" > /dev/null; then
      start_step "Mirror APK outputs (type-only)"
      if [[ "$DRY_RUN" == true ]]; then
        echo "+ cp -a '$apk_src2/'*.apk '$apk_dest2/'"
      else
        cp -a "$apk_src2"/*.apk "$apk_dest2/" 2>/dev/null || true
      fi
      info "APK(s) copied to: $apk_dest2"
      copied=true
    fi
  fi

  if [[ -n "${EFFECTIVE_FLAVOR:-}" && -d "$bundle_src_flavor" ]]; then
    local aab_dest="$dest_root/bundle/${EFFECTIVE_FLAVOR}${BUILD_TYPE^}"
    mkdir -p "$aab_dest" >/dev/null 2>&1 || true
    if compgen -G "$bundle_src_flavor/*.aab" > /dev/null; then
      start_step "Mirror AAB outputs"
      if [[ "$DRY_RUN" == true ]]; then
        echo "+ cp -a '$bundle_src_flavor/'*.aab '$aab_dest/'"
      else
        cp -a "$bundle_src_flavor"/*.aab "$aab_dest/" 2>/dev/null || true
      fi
      info "AAB(s) copied to: $aab_dest"
      copied=true
    fi
  fi
  if [[ -d "$bundle_src_type" ]]; then
    local aab_dest2="$dest_root/bundle/$BUILD_TYPE"
    mkdir -p "$aab_dest2" >/dev/null 2>&1 || true
    if compgen -G "$bundle_src_type/*.aab" > /dev/null; then
      start_step "Mirror AAB outputs (type-only)"
      if [[ "$DRY_RUN" == true ]]; then
        echo "+ cp -a '$bundle_src_type/'*.aab '$aab_dest2/'"
      else
        cp -a "$bundle_src_type"/*.aab "$aab_dest2/" 2>/dev/null || true
      fi
      info "AAB(s) copied to: $aab_dest2"
      copied=true
    fi
  fi

  if [[ "$copied" != true ]]; then
    info "No outputs to mirror yet (this may be expected for a clean build)."
  fi
}

# Try to extract applicationId from APK using available tools
get_package_name_from_apk() {
  local apk="$1"
  local pkg=""
  if command -v apkanalyzer >/dev/null 2>&1; then
    pkg=$(apkanalyzer manifest application-id "$apk" 2>/dev/null || true)
  fi
  if [[ -z "$pkg" ]] && command -v aapt >/dev/null 2>&1; then
    pkg=$(aapt dump badging "$apk" 2>/dev/null | sed -n "s/^package: name='\([^']*\)'.*/\1/p" | head -n1 || true)
  fi
  if [[ -z "$pkg" ]] && [[ "$USE_DOCKER" == true ]]; then
    # Fallback: use tools inside the docker image
    local img sdk bt
    img="${DOCKER_IMAGE:-$(docker_image_tag)}"
    if ! docker image inspect "$img" >/dev/null 2>&1 || [[ "$DOCKER_REBUILD" == true ]]; then
      img="$(docker_build_image)"
    fi
    sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"
    pkg=$(docker run --rm \
      -u "$(id -u):$(id -g)" \
      -v "$PROJECT_DIR":/workspace \
      -w /workspace \
      "$img" bash -lc \
      "/opt/android-sdk/cmdline-tools/latest/bin/apkanalyzer manifest application-id '$apk' 2>/dev/null || /opt/android-sdk/build-tools/$bt/aapt dump badging '$apk' | sed -n \"s/^package: name='\\([^']*\\)'.*/\\1/p\" | head -n1" 2>/dev/null || true)
  fi
  [[ -n "$pkg" ]] && echo "$pkg"
}

get_launchable_activity_from_apk() {
  local apk="$1"
  local act=""
  if command -v aapt >/dev/null 2>&1; then
    act=$(aapt dump badging "$apk" 2>/dev/null | sed -n "s/.*launchable-activity: name='\([^']*\)'.*/\1/p" | head -n1 || true)
  fi
  if [[ -z "$act" ]] && [[ "$USE_DOCKER" == true ]]; then
    local img sdk bt
    img="${DOCKER_IMAGE:-$(docker_image_tag)}"
    if ! docker image inspect "$img" >/dev/null 2>&1 || [[ "$DOCKER_REBUILD" == true ]]; then
      img="$(docker_build_image)"
    fi
    sdk="$(detect_compile_sdk)"; bt="$(desired_build_tools_version "$sdk")"
    act=$(docker run --rm \
      -u "$(id -u):$(id -g)" \
      -v "$PROJECT_DIR":/workspace \
      -w /workspace \
      "$img" bash -lc \
      "/opt/android-sdk/build-tools/$bt/aapt dump badging '$apk' | sed -n \"s/.*launchable-activity: name='\\([^']*\\)'.*/\\1/p\" | head -n1" 2>/dev/null || true)
  fi
  [[ -n "$act" ]] && echo "$act"
}

launch_installed_app() {
  local apk="$1"
  local pkg act
  pkg="$(get_package_name_from_apk "$apk" || true)"
  if [[ -z "$pkg" ]]; then
    warn "Could not determine applicationId from APK. Skipping auto-launch."
    return 0
  fi
  act="$(get_launchable_activity_from_apk "$apk" || true)"
  start_step "Launch app: $pkg"
  if [[ -n "$act" ]]; then
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ adb shell am start -n \"$pkg/$act\""
    else
      adb shell am start -n "$pkg/$act" || adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1
    fi
  else
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ adb shell monkey -p \"$pkg\" -c android.intent.category.LAUNCHER 1"
    else
      adb shell monkey -p "$pkg" -c android.intent.category.LAUNCHER 1
    fi
  fi
}

package_installed() {
  local pkg="$1"
  adb shell pm list packages "$pkg" 2>/dev/null | grep -q "^package:$pkg$"
}

uninstall_if_present() {
  local apk="$1"
  local pkg
  pkg="$(get_package_name_from_apk "$apk" || true)"
  if [[ -z "$pkg" ]]; then
    warn "Could not determine applicationId from APK. Skipping pre-uninstall."
    return 0
  fi
  if package_installed "$pkg"; then
    start_step "Uninstall existing: $pkg"
    if [[ "$DRY_RUN" == true ]]; then
      echo "+ adb uninstall \"$pkg\""
    else
      adb uninstall "$pkg" >/dev/null || true
    fi
  fi
}

run_assemble() {
  local task
  task="$(resolve_task_name assemble)"
  start_step "Gradle task: $task"
  if [[ "$USE_DOCKER" == true ]]; then
    validate_flavor "$FLAVOR"
    docker_run_gradle "$task"
  else
    run_gradle_task "$task"
  fi
  copy_build_outputs
  if [[ -n "${EFFECTIVE_FLAVOR:-}" ]]; then
    info "APK output: app/build/outputs/apk/$EFFECTIVE_FLAVOR/$BUILD_TYPE/ (or app/build/outputs/apk/$BUILD_TYPE/)"
  else
    info "APK output: app/build/outputs/apk/$BUILD_TYPE/"
  fi
}

run_install() {
  start_step "Ensure Android tools"
  ensure_android_tools
  if [[ -z "$(devices_available)" ]]; then
    info "No devices found. Attempting to start emulator '$AVD_NAME'..."
    start_emulator "$AVD_NAME"
  fi
  # Build APK, ensure clean install, then install and launch (consistent across modes)
  validate_flavor "$FLAVOR"
  local assemble_task apk
  assemble_task="$(resolve_task_name assemble)"
  if [[ "$USE_DOCKER" == true ]]; then
    start_step "Docker build for install: $assemble_task"
    docker_run_gradle "$assemble_task"
  else
    start_step "Gradle task: $assemble_task"
    run_gradle_task "$assemble_task"
  fi
  copy_build_outputs
  apk="$(find_built_apk)"
  uninstall_if_present "$apk"
  start_step "adb install: $apk"
  if [[ "$DRY_RUN" == true ]]; then
    echo "+ adb install -r \"$apk\""
  else
    adb install -r "$apk"
  fi
  launch_installed_app "$apk"
}

run_bundle() {
  local task
  task="$(resolve_task_name bundle)"
  start_step "Gradle task: $task"
  if [[ "$USE_DOCKER" == true ]]; then
    validate_flavor "$FLAVOR"
    docker_run_gradle "$task"
  else
    run_gradle_task "$task"
  fi
  copy_build_outputs
  if [[ -n "${EFFECTIVE_FLAVOR:-}" ]]; then
    info "AAB output: app/build/outputs/bundle/${EFFECTIVE_FLAVOR}${BUILD_TYPE^}/ (or app/build/outputs/bundle/$BUILD_TYPE/)"
  else
    info "AAB output: app/build/outputs/bundle/$BUILD_TYPE/"
  fi
}

case "$ACTION" in
  assemble)
    preflight
    run_assemble
    ;;
  install)
    preflight
    run_install
    ;;
  bundle)
    preflight
    run_bundle
    ;;
  clean)
    preflight
    start_step "Gradle clean"
    gradle clean
    ;;
  emulator-create)
    preflight
    CREATE_AVD=true
    start_step "Ensure Android tools"
    ensure_android_tools
    ensure_avd "$AVD_NAME"
    info "AVD '$AVD_NAME' is ready."
    ;;
  emulator-start)
    preflight
    start_emulator "$AVD_NAME"
    ;;
  doctor)
    preflight
    doctor
    ;;
  *)
    err "Unknown action: $ACTION"
    usage
    exit 2
    ;;
esac

info "DONE: Action '$ACTION' completed."
detect_os() {
  local u
  u="$(uname -s 2>/dev/null || echo unknown)"
  case "$u" in
    Darwin) echo macos;;
    Linux) echo linux;;
    *) echo unknown;;
  esac
}
