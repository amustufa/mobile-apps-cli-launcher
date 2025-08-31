# iOS CLI (ios-cli.sh) — Future Work

This document captures the plan and constraints for adding an iOS CLI to complement the existing Android and Flutter CLIs.

## Feasibility and Constraints
- macOS required: Apple’s iOS toolchain (Xcode, SDKs, codesign) only runs on macOS.
- Licensing: Apple’s terms prohibit redistributing Xcode/SDKs (e.g., inside Docker images). Building must happen on a Mac.
- Ubuntu host: Native iOS builds are not possible on Ubuntu; the best we can do is orchestrate a remote build on a Mac and pull artifacts back.

## What’s Required (on the Mac builder)
- Xcode + Command Line Tools: `xcodebuild`, `xcrun`, `simctl`, correct iOS SDK.
- Ruby toolchain: `bundler`, `cocoapods` (if the project uses pods), optionally `fastlane`.
- Signing: Apple Developer account, certificates (in a secure keychain), provisioning profiles, Team ID.
- Optional simulators/devices: Installed simulators for UI tests; physical device for on-device validation.

## Ubuntu-Friendly Design: Remote Orchestration
- Run builds on a remote Mac; drive the process from Ubuntu:
  - Sync: `rsync` (or `git checkout` on remote) to a workspace path, e.g., `/Users/build/work/<project>`.
  - Build: SSH to the Mac and run:
    - `bundle install && pod install` inside the `ios/` directory when needed.
    - `xcodebuild -workspace/-project ... -scheme <Scheme> -configuration <Debug|Release> -sdk iphoneos -archivePath <out>.xcarchive archive`.
    - `xcodebuild -exportArchive -archivePath <out>.xcarchive -exportOptionsPlist <plist> -exportPath <outdir>` to produce a signed `.ipa`.
  - Fetch: `scp` the `.xcarchive`, `.ipa`, `.dSYM` back into `.projects/<project>/outputs/ios/`.
  - Logs: Stream and store remote logs under `.projects/<project>/logs/ios-cli-*.log`.

## Proposed ios-cli.sh Interface (draft)
- Actions: `archive`, `export`, `build` (archive+export), `install-sim`, `install-device`, `doctor`.
- Common flags:
  - `--project-dir <path>`: Root of the iOS repo (contains `ios/`).
  - Remote: `--remote-host`, `--remote-user`, `--remote-path`, `--ssh-key`, `--ssh-port`.
  - Xcode: `--workspace/--project`, `--scheme`, `--configuration`, `--sdk`, `--destination`.
  - Export: `--export-options <plist>`, `--export-method <app-store|ad-hoc|enterprise|development>`.
  - CocoaPods/Fastlane toggles: `--use-pods`, `--use-fastlane`.
  - Logging: `--verbose`, `--dry-run`, `--log-file`.

## Signing and Security
- Keep signing assets on the Mac: store certificates/keys in a locked keychain.
- Optional Fastlane integration (`match`) to bootstrap signing on the remote Mac.
- Never copy private keys to Ubuntu. Only fetch built artifacts (IPA, dSYMs, logs).

## Optional Device/Simulator Flow
- Simulator (remote): `xcrun simctl` create/boot/install/launch (will display on the Mac).
- Physical device (Linux): If you have a developer-signed IPA, tools like `ideviceinstaller` (libimobiledevice) may install to a tethered iOS device. This is not guaranteed across iOS versions and still requires signing on macOS.

## Parity With Existing CLIs
- Per-project directories next to this launcher:
  - `.projects/<project>/logs`: Timestamped iOS logs.
  - `.projects/<project>/outputs/ios`: IPA, dSYM, xcarchive mirrors.
  - `.projects/<project>/workspace`: SSH known_hosts cache, temp rsync snapshots (if used).
- Preflight/doctor to verify SSH connectivity, Xcode presence, selected scheme/configuration on the Mac.

## Implementation Plan (phased)
1. SSH/Rsync foundation
   - Add `ios-cli.sh` with `--remote-*` config, `--dry-run`, logging, and rsync/ssh helpers.
2. Build commands (archive/export)
   - Implement `archive` and `export` via `xcodebuild`, parameterized by workspace/project, scheme, configuration.
3. Artifact mirroring
   - Fetch `.xcarchive`, `.ipa`, and `.dSYM` into `.projects/<project>/outputs/ios`.
4. CocoaPods support
   - Optionally run `bundle install` + `pod install` on the Mac if `ios/Podfile` exists.
5. Fastlane option
   - Allow `--use-fastlane` to call `fastlane gym` / `match` when present.
6. Simulator/device helpers (optional)
   - `install-sim` (remote), `install-device` (local if feasible), with best-effort support.
7. Documentation
   - Add `docs/ios-remote-setup.md` for preparing the Mac builder (Xcode, CLT, Ruby, Pods, Fastlane, keychain).

## Open Questions / Risks
- Access to a Mac builder (physical/VM/CI) and how it is provisioned.
- Managing secrets (App Store Connect/API keys, certificates) safely on the Mac.
- Project variability: workspaces vs projects; multiple schemes; Swift Package Manager vs CocoaPods; mixed targets.

## Next Steps
- Confirm whether you have a reachable Mac build host and how you prefer to provision it.
- I can scaffold `ios-cli.sh` (remote orchestrator) and `docs/ios-remote-setup.md`, then iterate with your environment specifics.

