# Android CLI (android-cli.sh)

This README documents `android-cli.sh`: a friendly CLI to build, test, and install an Android app without Android Studio. It supports host and Docker builds, manages AVDs, performs diagnostics, and keeps build caches/logs outside your project tree.

## Overview
- Build on host or inside Docker
- Resolve Gradle tasks dynamically (supports custom naming)
- Create/start AVDs and install APKs automatically
- Robust logs, dry-run, and verbose tracing
- Auto-heal common KAPT/JDK module issues
- Per-project workspace outside your repo to avoid littering files

## Requirements
- Project with Gradle wrapper: `gradlew` at project root
- For emulator/device actions on host: `adb`, `avdmanager`, `emulator`
- Docker for containerized builds
- JDK aligned with AGP (the script helps pick the right JDK when possible)

Tip: Use the setup helper to install prerequisites: `./android-cli-setup.sh`.

## Directory Layout (per project)
All non-source artifacts are placed next to the script under `.projects/<project_name>/`:

- `logs/`: timestamped run logs (default location)
- `workspace/`
  - `.gradle-cache/`: Gradle user home inside container
  - `.android-sdk/`: Android SDK cache inside container
  - `.home/`: Container HOME to keep `~/.android` out of your repo
- `outputs/`: Mirrored build outputs from your project
  - `apk/<flavor>/<buildType>/*.apk`
  - `bundle/<flavor><BuildType>/*.aab`
- `generated/`
  - `Dockerfile.<image-tag>`: The exact generated Dockerfile used for the image
  - `Dockerfile.latest`: Latest generated Dockerfile copy

The project tree remains clean. Build outputs (APKs/AABs) still appear under your project’s `app/build/...` as usual.
The script also mirrors those artifacts into `.projects/<project>/outputs/` for easy access outside the repo.

## Actions
- `assemble`: Build an APK for the specified flavor/build type
- `install`: Build and install on an emulator or connected device (starts/creates AVD if needed)
- `bundle`: Build a release AAB for the specified flavor/build type
- `clean`: Run `gradle clean`
- `emulator-create`: Ensure/create an AVD with the given system image
- `emulator-start`: Boot a named AVD and wait for readiness
- `doctor`: Diagnose environment and print fixes (no changes)

## Common Flags
- `-p, --project-dir <path>`: Project root (required)
- `-f, --flavor <name>`: Product flavor (default: `dev`)
- `-t, --type <name>`: Build type (`debug` or `release`, default: `debug`)
- `-n, --avd <name>`: AVD name for emulator/install (default: `emu-api32`)
- `--create-avd`: Create the AVD automatically if missing
- `--system-image "<id>"`: System image for AVD create (e.g., `"system-images;android-32;google_apis;x86_64"`)
- `--java11 <path>`: Use this JDK 11 for Gradle (AGP 7.x)
- `-v, --verbose`: Bash xtrace for detailed tracing
- `--log-file <path>`: Custom logfile (default lives under `.projects/.../logs/`)
- `--dry-run`: Print actions and commands without executing

## Docker Flags
- `--docker`: Build inside Docker (recommended for consistent toolchains)
- `--docker-image <name>`: Use this image instead of the auto-generated tag
- `--docker-rebuild`: Force rebuild of the Docker image

## How Docker Mode Works
1. Auto-detects project needs:
   - AGP version → required JDK (AGP 8+: JDK 17; AGP 7.x: JDK 11)
   - `compileSdk` and appropriate build-tools
2. Generates a Dockerfile and builds a local image (persisted to `.projects/<project>/generated/`).
   - Default base: `openjdk:17-jdk-slim`
   - Image tag naming: `<project-name>-android-build:agp<agp>-sdk<compileSdk>-bt<buildTools>-jdk<jdk>`
     - `<project-name>` is derived from the project directory name, lowercased and sanitized to `[a-z0-9._-]`.
3. Runs Gradle in the container with mounts:
   - Project source: `-v <project>:/workspace`
   - Gradle cache: `-v .projects/<project>/workspace/.gradle-cache:/workspace/.gradle-cache`
   - Android SDK: `-v .projects/<project>/workspace/.android-sdk:/workspace/.android-sdk`
   - Container HOME: `-v .projects/<project>/workspace/.home:/workspace/.home` and `HOME=/workspace/.home`
   - Container user: `-u <host UID>:<host GID>` so outputs aren’t root-owned
4. Proxy variables `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` are forwarded if set.

Note: The script ensures all workspace mounts exist and are writable. If not, it transparently switches to a user-scoped fallback path (e.g., `workspace-u1000`).

## Emulator and AVD
- Ensure/create an AVD: `emulator-create` with `--system-image`
- Start an AVD: `emulator-start` (waits for `sys.boot_completed`)
- `install` action will autostart the AVD if no devices are connected

## Doctor Diagnostics
- Validates `gradlew` presence and Java vs AGP requirements
- Checks Android SDK root and PATH for `sdkmanager/adb/avdmanager/emulator`
- Reports flavors from `app/buildflavors.gradle`
- Examines Docker availability and planned image tag
- Verifies AVD existence and local system image presence

## Gradle Task Auto-Resolution
Resolves tasks dynamically to handle customized naming. For a given base (`assemble`, `install`, `bundle`), tries:
1. `<base><Flavor><BuildType>` (e.g., `assembleDevDebug`)
2. `<base><BuildType><Flavor>`
3. `<base><Flavor>`
4. `<base><BuildType>`
5. `<base>`

In `--dry-run`, tasks are assumed to exist so you can preview commands.

## Logging
- All output is timestamped and tee’d to a logfile under `.projects/<project>/logs/`
- `--log-file` can override the destination
- `--verbose` adds command tracing (`set -x`)

## Auto-Healing Build Logic
- Detects KAPT + JPMS issues (e.g., “does not export com.sun.tools.javac.main”)
  - Retries with JDK 11 if available (AGP 7.x)
  - Otherwise retries with JPMS `--add-exports/--add-opens` flags

## Quick Start
- Host APK build: `./android-cli.sh assemble --project-dir <proj> -f dev -t debug`
- Docker build + install: `./android-cli.sh install --project-dir <proj> --docker -f dev -t debug --avd emu-api32 --create-avd --system-image "system-images;android-32;google_apis;x86_64"`
- Doctor only: `./android-cli.sh doctor --project-dir <proj> -f dev -t debug --avd emu-api32 --system-image "system-images;android-32;google_apis;x86_64"`

## Makefile Integration
Example wrapper (adjust paths):

```
CLI := /absolute/path/to/android-cli.sh
PROJECT_DIR ?= /absolute/path/to/your/project
FLAVOR ?= dev
TYPE   ?= debug
AVD    ?= emu-api32

.PHONY: assemble install bundle doctor

assemble:
	$(CLI) assemble --project-dir $(PROJECT_DIR) -f $(FLAVOR) -t $(TYPE)

install:
	$(CLI) install  --project-dir $(PROJECT_DIR) --docker -f $(FLAVOR) -t $(TYPE) --avd $(AVD) --create-avd

bundle:
	$(CLI) bundle   --project-dir $(PROJECT_DIR) -f $(FLAVOR) -t release

doctor:
	$(CLI) doctor   --project-dir $(PROJECT_DIR) -f $(FLAVOR) -t $(TYPE) --avd $(AVD) --system-image "system-images;android-32;google_apis;x86_64"
```

## Troubleshooting
- Permissions on workspace caches
  - Symptom: Permission denied under `/workspace/.android-sdk` or `.gradle-cache`, or Gradle wrapper lock file errors.
  - Fix: The script now ensures writable paths and auto-falls back to user-scoped workspace paths. No manual action needed.

- Project path polluted with `.android/`
  - Cause: Old runs set `HOME=/workspace` (project root), so `~/.android` landed in your repo.
  - Fix: Current script sets `HOME=/workspace/.home` and mounts a dedicated host dir; nothing writes to `<project>/.android` anymore.

- Dockerfile inspection
  - Look under `.projects/<project>/generated/` for the exact Dockerfile used (`Dockerfile.latest`).

- Missing host tools
  - If `sdkmanager/adb/avdmanager/emulator` are missing on host, prefer `--docker` for builds, or install tools via `android-cli-setup.sh`.

- Task not found errors
  - Ensure the flavor/build type exist. The script tries multiple task name patterns but will still fail if none exist.

## Security Notes
- Release signing: This CLI doesn’t expose secrets. Keep keystores secure and configure signing in your Gradle files as usual.

## Where to Find Artifacts
- APK: `app/build/outputs/apk/<flavor>/<buildType>/app-<flavor>-<buildType>.apk`
- AAB: `app/build/outputs/bundle/<flavor><BuildType>/app-<flavor>-<buildType>.aab`
