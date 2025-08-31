Flutter CLI Assumptions and Notes

Scope
- CLI targets Android builds of Flutter apps. iOS/macOS builds are out of scope.
- Works on macOS and Ubuntu (Linux); Windows is not supported.

Project Structure Assumptions
- A valid Flutter project with `pubspec.yaml` at the root, and an Android module under `android/`.
- Gradle wrapper present under `android/gradlew` (Flutter creates this).
- Product flavors are optional. If no flavors are defined, the CLI automatically builds non-flavored tasks (e.g., `assembleDebug`).

Flavor Handling
- Detects flavors from Groovy (`android/app/build.gradle`) and Kotlin DSL (`android/app/build.gradle.kts`).
- If a requested `--flavor` is not found, the CLI logs a warning and proceeds without the flavor (so tasks like `assembleDebug` run).
- Output mirroring organizes artifacts under `.projects/<project>/outputs/.../<effective-flavor-or-default>/<type>`.

Docker vs Host
- Host mode requires `flutter` and Android SDK tools (`adb`, `avdmanager`, `emulator`) on PATH.
- Docker mode installs Flutter and Android SDK inside the image for reproducible builds.
- Container HOME is set to `/workspace/.home` to prevent `.android` directories from appearing in your project.
- Caches and SDK are mounted from `.projects/<project>/workspace` to avoid root-owned files and to speed up repeated builds.

Emulator
- The CLI can create and start an AVD using host tools. On headless servers you may need hardware acceleration and/or a no-window configuration.
- Provide `--system-image` for creation, e.g., `system-images;android-33;google_apis;x86_64`.

OS-Specific Notes
- macOS: Prefer installing Flutter via Homebrew cask or cloning the repo; ensure `ANDROID_SDK_ROOT` and PATH exports are set in your shell profile.
- Ubuntu: `flutter-cli-setup.sh` offers to add your user to the `docker` group; log out/in or run `newgrp docker` to apply immediately.

Permissions and Workspaces
- The CLI writes logs, caches, and generated files under `.projects/<project>/` next to the script, not in your app repo.
- If default locations are not writable, it automatically switches to user-suffixed fallbacks (e.g., `workspace-u<uid>`).

Limitations
- The CLI does not manage release signing. Configure keystores and signing configs in your Gradle files.
- The CLI focuses on Android targets; web/desktop platforms are not handled.

Troubleshooting Tips
- Task not found: If you pass an invalid `--flavor`, the CLI continues without it, but if tasks still fail, run `./gradlew tasks --all` under `android/` to inspect available tasks.
- No devices: Use `--avd <name> --create-avd --system-image <id>` or connect a device with `adb` enabled.
- Docker permissions (Linux): Add your user to the `docker` group and re-login or run `newgrp docker`.

