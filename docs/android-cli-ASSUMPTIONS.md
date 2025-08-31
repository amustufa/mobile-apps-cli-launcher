# Android CLI Assumptions and Expectations

This document summarizes the assumptions embedded in `android-cli.sh` (the main CLI) and `android-cli-setup.sh` (the setup helper). Understanding these will help avoid surprises in diverse environments.

## General Project Assumptions
- `--project-dir` points to an Android project with an executable `gradlew` at its root.
- `app/build.gradle` exists; standard output paths are used under `app/build/outputs/...`.
- Flavors: Optional `app/buildflavors.gradle` lists flavors using `productFlavors { <name> { ... } }`.
- AGP version detection: Root `build.gradle` contains `com.android.tools.build:gradle:X.Y.Z` (simple string match).
- compileSdk detection: `app/build.gradle` contains a simple `compileSdk <number>` on one line.
- Gradle task names follow conventional patterns or close variants (resolver tries multiple patterns).

## CLI Runtime Assumptions
- Script runs on bash (`#!/usr/bin/env bash`) with `set -euo pipefail`.
- Standard Unix tools available: `awk`, `sed`, `grep`, `sort`, `ls`, `cp`.
- The script directory is writable to create per-project folders:
  - `.projects/<project>/logs`, `/workspace`, `/outputs`, `/generated`.
  - If defaults are not writable, the CLI selects user-suffixed fallbacks (e.g., `workspace-u<uid>`), but still assumes the base script location is writable.
- Docker (when used) is installed, reachable, and has external network access to fetch images and cmdline-tools.
- Proxy variables (`HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`) are set by the user when needed; the CLI forwards them to Docker build/run.
- Container policy: Base image provides JDK 17; Gradle is pinned to JDK 11 for AGP 7.x via `-Dorg.gradle.java.home=/usr/lib/jvm/java-11-openjdk-amd64`.
- APK metadata tools: If `apkanalyzer`/`aapt` are not present on host, Docker-mode fallbacks inside the image are used.

## Docker and Permissions Assumptions
- Container runs as host UID:GID (`-u $(id -u):$(id -g)`).
- Host bind mounts must be user-writable. The CLI pre-creates and validates:
  - `workspace/.gradle-cache`, `workspace/.android-sdk`, `workspace/.home`.
- The container `HOME` is `/workspace/.home` to keep `~/.android` out of the project tree.

## Setup (android-cli-setup.sh) Assumptions
- Internet access and privileges to install packages:
  - macOS: Homebrew casks and formulae.
  - Ubuntu: apt with `sudo`, systemd present to enable the Docker service.
- Interactive prompts are available unless `--non-interactive` is provided.
- When `--with-android-sdk` is used, the chosen `--sdk-root` is writable and appropriate for long-term use.

## OS-Specific Assumptions

### macOS
- Package manager: Homebrew is used to install Docker Desktop.
- Admin rights: User can install and run applications; the setup may run `open -a Docker`.
- BSD vs GNU tools: Some parsing paths use GNU options (`grep --include`, `sort -V`, `sed -E`). On macOS these may require GNU utilities.
- AVD/Emulator: System image architecture must match host CPU (Intel vs Apple Silicon). Examples use `x86_64`; Apple Silicon often needs `arm64-v8a` images.

### Ubuntu
- apt is available with `sudo` to install Docker Engine and dependencies.
- systemd is present; the Docker daemon is enabled and started.
- The user can be added to the `docker` group to run docker without `sudo` (the setup offers this interactively and suggests `newgrp docker`).

## Known Fragile Spots
- AGP and compileSdk parsing can fail if Gradle files are non-standard (Kotlin DSL, version catalogs, dynamic logic). Docker builds still work, but some doctor messages may be incomplete.
- If the script directory is not writable (e.g., installed under `/usr/local/bin`), per-project workspace creation fails. Move the script or use an alternate workspace root.
- On macOS, host-side parsing that requires GNU utilities can fail. Prefer Docker mode to minimize host dependencies.
- System image compatibility (Intel vs Apple Silicon) must be ensured by the user.

## Mitigations and Recommendations
- Prefer `--docker` for builds to sidestep host JDK/SDK drift and GNU/BSD differences.
- Ensure `ANDROID_SDK_ROOT` and PATH include `cmdline-tools/latest/bin`, `platform-tools`, and `emulator` if you use an AVD on host.
- For proxies, export `HTTP_PROXY`, `HTTPS_PROXY`, and `NO_PROXY` prior to running the CLI; these are passed through to Docker.
- If your Gradle is highly customized, run with `--dry-run -v` to inspect resolved tasks; consider adding a project-specific wrapper Makefile.
- If your environment forbids writing under the script directory, consider relocating the script to a writable path. (We can add a `--workspace-root` override if needed.)

