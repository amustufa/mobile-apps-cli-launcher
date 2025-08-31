# Android CLI Usage (Step-by-step)

This guide walks an end user through running `android-cli.sh` to build and install an Android app without Android Studio.

The CLI supports both host and Docker builds. The recommended path is Docker for builds, with host tools only for emulator/device installation.

## 0) Prerequisites (first time only)
- macOS or Ubuntu machine
- Docker installed and responding
- Android SDK tools for emulator (adb, avdmanager, emulator) if you plan to use an AVD on the host

Run the setup helper to install what you need:

- Docker only:
  - `./android-cli-setup.sh`
- Add Java 11 (recommended for AGP 7.x host builds):
  - `./android-cli-setup.sh --java11`
- Install Android SDK tools (if you want to run an AVD on host):
  - `./android-cli-setup.sh --with-android-sdk --sdk-root "$HOME/Android"`
- Install emulator + system image and create an AVD (example):
  - `./android-cli-setup.sh --with-android-sdk --system-image "system-images;android-32;google_apis;x86_64" --avd emu-api32 --create-avd`

Note: On Ubuntu, the setup can add your user to the `docker` group so you can run docker without sudo (you may need to re‑login or run `newgrp docker`).

## 1) Identify your project directory
The Android project must contain `gradlew` at its root.
- Example: `/path/to/your/project` (replace in commands below)

## 2) Run diagnostics (Doctor)
Doctor validates Java/AGP, Android SDK, Docker, flavors, and AVDs. It makes no changes.

```
./android-cli.sh doctor \
  --project-dir /path/to/your/project \
  -f dev -t debug \
  --avd your-avd-name \
  --system-image "system-images;android-32;google_apis;x86_64"
```

If doctor says the AVD is missing, continue to step 3.

## 3) Create the emulator (if missing)
Create an AVD with your chosen name and a valid system image ID:

```
./android-cli.sh emulator-create \
  --project-dir /path/to/your/project \
  --avd your-avd-name \
  --system-image "system-images;android-32;google_apis;x86_64"
```

You can list installed images with `sdkmanager --list` (host), or use the setup helper to install one.

## 4) Start the emulator (or connect a device)
Start the AVD and wait until it’s booted:

```
./android-cli.sh emulator-start \
  --project-dir /path/to/your/project \
  --avd your-avd-name
```

Alternatively, plug in an Android device with USB debugging enabled.

## 5) Build an APK (assemble)
Host build:
```
./android-cli.sh assemble \
  --project-dir /path/to/your/project \
  -f dev -t debug
```

Docker build (recommended):
```
./android-cli.sh assemble \
  --project-dir /path/to/your/project \
  --docker \
  -f dev -t debug
```

## 6) Install and auto‑launch the app
This builds (if needed), installs on the connected/started device/AVD, and launches the app.

```
./android-cli.sh install \
  --project-dir /path/to/your/project \
  --docker \
  -f dev -t debug \
  --avd your-avd-name \
  --create-avd \
  --system-image "system-images;android-32;google_apis;x86_64"
```

- If no device is connected, the CLI will start the AVD (or create it if `--create-avd` is provided).
- If the app is already installed, the CLI uninstalls it first to ensure a clean install.

## 7) Build a release bundle (AAB)
```
./android-cli.sh bundle \
  --project-dir /path/to/your/project \
  --docker \
  -f prod -t release
```

## Useful options
- `--dry-run`: Print what would happen without executing
- `-v/--verbose`: Enable detailed bash tracing
- `--log-file <path>`: Custom logfile path (defaults to `.projects/<project>/logs/android-cli-<timestamp>.log`)
- `--docker-image <name>`: Use a prebuilt image tag
- `--docker-rebuild`: Force rebuild the Docker image

## Where to find outputs and logs
- In project tree (standard Gradle paths):
  - APK: `app/build/outputs/apk/<flavor>/<buildType>/`
  - AAB: `app/build/outputs/bundle/<flavor><BuildType>/`
- Mirrored for convenience (outside your repo):
  - `.projects/<project>/outputs/apk/<flavor>/<buildType>/`
  - `.projects/<project>/outputs/bundle/<flavor><BuildType>/`
- Logs: `.projects/<project>/logs/`
- Generated Dockerfile(s): `.projects/<project>/generated/` (`Dockerfile.latest` and per‑image copies)

## Tips and troubleshooting
- Prefer `--docker` when host Java/SDK tooling isn’t aligned with your project
- If `doctor` reports missing Android tools on host, either install them with `android-cli-setup.sh` or rely on Docker for builds and only use host tools for emulator and adb
- Device unauthorized: reconnect USB, run `adb kill-server && adb start-server`, and accept the device prompt
- The CLI keeps its own per‑project workspace and won’t pollute your repo (no `.android` under the project)

## Makefile shortcuts (optional)
Create a small wrapper to avoid retyping flags:

```
CLI := /absolute/path/to/android-cli.sh
PROJECT_DIR ?= /absolute/path/to/your/project
FLAVOR ?= dev
TYPE   ?= debug
AVD    ?= your-avd-name

.PHONY: assemble install bundle doctor
assemble:
	$(CLI) assemble --project-dir $(PROJECT_DIR) --docker -f $(FLAVOR) -t $(TYPE)
install:
	$(CLI) install  --project-dir $(PROJECT_DIR) --docker -f $(FLAVOR) -t $(TYPE) --avd $(AVD) --create-avd
bundle:
	$(CLI) bundle   --project-dir $(PROJECT_DIR) --docker -f $(FLAVOR) -t release
doctor:
	$(CLI) doctor   --project-dir $(PROJECT_DIR) -f $(FLAVOR) -t $(TYPE) --avd $(AVD) --system-image "system-images;android-32;google_apis;x86_64"
```

