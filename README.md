Android + Flutter CLI Launcher

Overview
- Purpose: A pair of robust, user-friendly CLI tools to build, install, and manage Android and Flutter apps without Android Studio.
- Scope: Runs on macOS and Ubuntu. Supports host and Docker builds, emulator management, resilient logging, and per-project workspaces outside the app repos.

Key Features
- Unified workflow for Android and Flutter projects.
- Per-project directories under the launcher: `.projects/<project>/logs`, `workspace`, `outputs`, `generated`.
- Docker builds with pinned toolchains and container HOME isolation (prevents `.android` in your project root).
- AVD lifecycle helpers (create, start, wait-until-boot) and install/launch on emulator or device.
- Task auto-detection and graceful handling of missing flavors or custom task names.
- Rich logging with `--verbose`, `--dry-run`, and timestamped logs.

Components
- `android-cli.sh`: Android Gradle helper (assemble/install/bundle/clean/emulator/doctor).
- `android-cli-setup.sh`: Installs Docker; optionally JDK 11 and Android cmdline tools; guides Ubuntu docker group.
- `flutter-cli.sh`: Flutter helper for Android builds (assemble/install/bundle/clean/emulator/doctor).
- `flutter-cli-setup.sh`: Installs Docker; optionally Flutter and Android cmdline tools; guides Ubuntu docker group.
- Docs (see `docs/`):
  - Android: `android-cli-README.md`, `android-cli-USAGE.md`, `android-setup-README.md`, `android-cli-ASSUMPTIONS.md`.
  - Flutter: `flutter-cli-README.md`, `flutter-cli-USAGE.md`, `flutter-setup-README.md`, `flutter-cli-ASSUMPTIONS.md`.
  - Example: `Makefile.flutter` for Flutter projects.

Per-Project Directory Layout
- Location: next to these scripts, under `.projects/<project>/` where `<project>` is your app folder name.
- `logs/`: Timestamped run logs (e.g., `android-cli-*.log`, `flutter-cli-*.log`).
- `workspace/`: Writable caches mounted into Docker containers
  - Android: `.gradle-cache`, `.android-sdk`, `.home`
  - Flutter: `.pub-cache`, `.android-sdk`, `.gradle-cache`, `.home`
  - HOME is set to `/workspace/.home` for containers so no `.android` appears in your project.
- `outputs/`: Mirrored build artifacts (APKs/AABs), organized by `<flavor-or-default>/<buildType>`.
- `generated/`: Generated Dockerfiles used to build images.
- Automatic fallbacks: if defaults aren’t writable, the CLI switches to user-suffixed dirs (e.g., `workspace-u<uid>`).

Quick Start
- Android (host):
  - Setup tools: `./android-cli-setup.sh --with-android-sdk`
  - Build APK: `./android-cli.sh assemble --project-dir /path/to/android-app -f dev -t debug`
  - Install to emulator: `./android-cli.sh install --project-dir /path/to/android-app -f dev -t debug --avd api33 --create-avd --system-image "system-images;android-33;google_apis;x86_64"`
- Android (docker):
  - `./android-cli.sh bundle --project-dir /path/to/android-app -f prod -t release --docker`
- Flutter (host):
  - Setup: `./flutter-cli-setup.sh --install-flutter --with-android-sdk`
  - Build APK: `./flutter-cli.sh assemble --project-dir /path/to/flutter-app -t debug`
  - Install to emulator: `./flutter-cli.sh install --project-dir /path/to/flutter-app -t debug --avd api33 --create-avd`
- Flutter (docker):
  - `./flutter-cli.sh bundle --project-dir /path/to/flutter-app -t release --docker`

Makefile Integration
- Monorepo-style (in this repo): Use `PLATFORM` to switch between Android and Flutter.
  - APK: `make assemble PLATFORM=flutter PROJECT_DIR=/path/to/flutter-app TYPE=debug`
  - AAB: `make bundle PLATFORM=android PROJECT_DIR=/path/to/android-app FLAVOR=prod TYPE=release DOCKER=1`
- Flutter project example: copy `Makefile.flutter` into your app and set `PROJECT_DIR`.

Docker Mode
- Auto-detects compileSdk/build-tools (Android) and builds project-tagged images.
- Android image tag: `<project>-android-build:agp<agp>-sdk<sdk>-bt<bt>-jdk<jdk>`.
- Flutter image tag: `<project>-flutter-build:flutter-<channel>-sdk<sdk>-bt<bt>`.
- Binds workspace caches from `.projects/<project>/workspace` and runs as your UID:GID to avoid root-owned files.
- Proxy env (`HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY`) passed through when set.

Emulator & Devices
- `emulator-create`: Ensures an AVD exists for `--avd` with `--system-image`.
- `emulator-start`: Boots the AVD and waits until `sys.boot_completed=1`.
- `install`: Builds, installs via `adb install -r`, and attempts to launch the app.

Task & Flavor Handling
- Android: Detects flavors from Groovy or Kotlin DSL; only uses requested flavor if it exists. Task selection tries multiple patterns and supports module-prefixed task names (e.g., `:app:assembleDebug`).
- Flutter: Detects flavors similarly; if not found, drops `--flavor` and builds non-flavor tasks (e.g., `assembleDebug`).

Troubleshooting
- Permission issues in caches: The CLIs auto-switch to writable, user-scoped workspace dirs and always run containers as your UID/GID.
- “Task not found”: The CLIs fall back to non-flavor tasks when flavors are missing; verify with `./gradlew tasks --all` if needed.
- Docker permission denied (Ubuntu): Add your user to the `docker` group and re-login, or run `newgrp docker` (the setup scripts guide you).
- Logs: Inspect `.projects/<project>/logs/*.log` for full command traces and diagnostics.

Security & Signing
- You control keystores and signing configs within your project. The CLIs do not handle or transmit secrets.
- For Play Store releases, configure signing in Gradle/Flutter project files as usual.

Supported Platforms
- macOS (Docker Desktop) and Ubuntu (Docker Engine). Windows is not supported.

Documentation
- See the `docs/` folder for detailed setup, usage guides, assumptions, and an example Makefile for Flutter.

