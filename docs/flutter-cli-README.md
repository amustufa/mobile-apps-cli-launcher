Flutter CLI (flutter-cli.sh)

Overview
- Purpose: Build, install, and manage Flutter Android apps without Android Studio.
- Key features: per-project logs/workspace/outputs, Dockerized builds, host emulator integration, resilient logging.

Per-Project Directories
- Logs: `.projects/<project>/logs` (timestamped `flutter-cli-*.log`).
- Workspace: `.projects/<project>/workspace` with `.pub-cache`, `.android-sdk`, `.gradle-cache`, `.home`.
- Outputs: `.projects/<project>/outputs` mirrors APK/AAB artifacts after each build.
- Fallbacks: If default dirs aren’t writable, uses user-suffixed alternatives automatically.

Docker Behavior
- Image: `<project>-flutter-build:flutter-stable-sdk<sdk>-bt<bt>` built on first use (or set via `--docker-image`).
- Container HOME: `/workspace/.home` keeps `.android` from polluting your repo.
- Mounts: pub cache, Android SDK, Gradle cache, and home are bind-mounted from `.projects/<project>/workspace`.
- Pre-steps: Runs `flutter pub get` before build, accepts Android licenses in the image, and precaches Android artifacts.

Actions
- `assemble`: `flutter build apk` with `--debug|--release|--profile` and optional `--flavor`.
- `install`: Builds APK, starts emulator if needed, installs with `adb install -r`, launches app.
- `bundle`: `flutter build appbundle` for Play Store releases.
- `clean`: `flutter clean`.
- `emulator-create|emulator-start`: Manage AVDs using host SDK tools.
- `doctor`: Show detected config, versions, and PATH expectations.

Common Flags
- `--project-dir <path>`: Flutter project root (has `pubspec.yaml`).
- `-f, --flavor <name>`: Optional product flavor; omitted for single-flavor apps.
- `-t, --type <mode>`: `debug|release|profile`.
- `--docker [--docker-image <tag>] [--docker-rebuild]`: Use containerized builds.
- `-n, --avd <name> [--create-avd] [--system-image <id>]`: Emulator options.
- `-v, --verbose`, `--dry-run`, `--log-file <path>`.

Outputs
- APKs: `build/app/outputs/flutter-apk` mirrored to `.projects/<project>/outputs/apk/<flavor-or-default>/<type>`.
- AABs: `build/app/outputs/bundle` mirrored to `.projects/<project>/outputs/bundle/<flavor-or-default>/<type>`.

Notes
- Flavors are validated against `android/app/build.gradle` if present; otherwise warn-only.
- Host mode requires Flutter and Android tools on PATH; container mode isolates these.

