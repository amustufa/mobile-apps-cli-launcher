Flutter Setup Guide (macOS + Ubuntu)

Script
- Run `./flutter-cli-setup.sh` to install Docker and optionally Flutter + Android SDK.

macOS
- Docker: Installs Docker Desktop via Homebrew cask and starts it.
- Flutter: Installs via Homebrew cask or git clone to `--flutter-dir`. Add to PATH:
  - `export PATH="$HOME/flutter/bin:$PATH"`
- Android SDK: Installs commandline-tools under `--sdk-root` and adds PATH:
  - `export ANDROID_SDK_ROOT="$HOME/Android"`
  - `export PATH="$ANDROID_SDK_ROOT/cmdline-tools/latest/bin:$ANDROID_SDK_ROOT/platform-tools:$ANDROID_SDK_ROOT/emulator:$PATH"`

Ubuntu
- Docker: Installs Docker Engine, offers to add your user to the `docker` group and `newgrp docker`.
- Flutter: Installs via `snap` or git clone to `--flutter-dir` and prints PATH instructions.
- Android SDK: Installs commandline-tools under `--sdk-root` (default `$HOME/Android`) and configures PATH.

Create an Emulator (optional)
- Include: `--with-android-sdk --system-image "system-images;android-33;google_apis;x86_64" --avd pixel-api33 --create-avd`.

Verify
- `flutter doctor -v`
- `adb --version`, `sdkmanager --list`

Notes
- On Ubuntu, after adding the `docker` group, log out/in or run `newgrp docker`.
- The CLIs support Docker builds that set container HOME to avoid writing `.android` in your project.

