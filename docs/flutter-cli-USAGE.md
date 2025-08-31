Flutter CLI Usage

Quick Start
- Setup (macOS): `./flutter-cli-setup.sh --install-flutter --with-android-sdk`
- Setup (Ubuntu): `./flutter-cli-setup.sh --install-flutter --with-android-sdk --system-image "system-images;android-33;google_apis;x86_64" --avd pixel-api33 --create-avd`

Build
- APK (host): `./flutter-cli.sh assemble --project-dir /path/to/app -t debug`
- APK (docker): `./flutter-cli.sh assemble --project-dir /path/to/app -t debug --docker`
- APK with flavor: `./flutter-cli.sh assemble -p /path/to/app -f dev -t debug`
- AAB (release): `./flutter-cli.sh bundle -p /path/to/app -f prod -t release --docker`

Install + Launch
- `./flutter-cli.sh install -p /path/to/app -f dev -t debug --avd pixel-api33 --create-avd`

Emulator
- Create: `./flutter-cli.sh emulator-create -p /path/to/app --avd pixel-api33 --system-image "system-images;android-33;google_apis;x86_64"`
- Start: `./flutter-cli.sh emulator-start -p /path/to/app --avd pixel-api33`

Logs and Outputs
- Logs: `.projects/<project>/logs/flutter-cli-*.log`
- APKs: `.projects/<project>/outputs/apk/<flavor-or-default>/<type>`
- AABs: `.projects/<project>/outputs/bundle/<flavor-or-default>/<type>`

Makefile Options
- Monorepo Makefile: `make assemble PLATFORM=flutter PROJECT_DIR=/path/to/app TYPE=debug DOCKER=1`
- Example Makefile: see `Makefile.flutter` (copy into your app and set `PROJECT_DIR`).

