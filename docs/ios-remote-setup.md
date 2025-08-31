# iOS Remote Builder Setup (macOS)

This guide prepares a macOS machine to act as the remote builder that `ios-cli.sh` will orchestrate from Ubuntu.

## 1) System prerequisites
- macOS: current or recent (e.g., 13/14/15). Admin access required.
- Xcode: install from App Store or developer.apple.com; open once to finish setup.
- Command Line Tools: `xcode-select --install` (or via Xcode preferences).
- Accept license: `sudo xcodebuild -license accept`.
- Select Xcode: `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.

## 2) Developer tooling
- Homebrew (optional, recommended): https://brew.sh
- Ruby/Bundler (for CocoaPods/Fastlane):
  - `brew install ruby` (or use system Ruby)
  - `gem install bundler`
- CocoaPods (if the project uses Pods):
  - `sudo gem install cocoapods` (or `bundle install` with a Gemfile)
- Fastlane (optional but helpful for signing/build automation):
  - `sudo gem install fastlane` (or via Bundler)

## 3) Apple signing assets
- Apple Developer account with appropriate roles.
- Certificates and private keys (.p12) imported into a secure keychain (e.g., login).
- Provisioning profiles installed in `~/Library/MobileDevice/Provisioning Profiles/`.
- Team ID and bundle identifiers configured in Xcode project/targets.
- Optional: Use Fastlane Match to manage certificates/profiles from a private repo.

## 4) Xcode project readiness
- Ensure a shared Scheme exists (Product → Scheme → Manage Schemes → Shared) for CI builds.
- Confirm build settings for `Release` and `Debug` configurations.
- If using CocoaPods: run `bundle install` and `pod install` within the `ios/` directory; commit the workspace or ensure repeatable pod installs.
- Validate with:
  - List schemes: `xcodebuild -list -workspace <Your>.xcworkspace`
  - Simple build: `xcodebuild -workspace <Your>.xcworkspace -scheme <Scheme> -configuration Debug -sdk iphonesimulator build`

## 5) Simulators (optional)
- Install iOS simulators via Xcode → Settings → Platforms → iOS.
- Create and list devices:
  - `xcrun simctl list devicetypes`
  - `xcrun simctl create "CI iPhone 15" com.apple.CoreSimulator.SimDeviceType.iPhone-15`
  - `xcrun simctl boot <UDID>`
  - `xcrun simctl install <UDID> <path-to-app/ipa>`

## 6) SSH access for remote orchestration
- Create a dedicated user (e.g., `build`).
- Enable Remote Login: System Settings → General → Sharing → Remote Login (SSH).
- Add your Ubuntu machine’s public key to `~build/.ssh/authorized_keys`.
- Test from Ubuntu: `ssh build@mac-host.local 'xcodebuild -version'`.
- Recommended: set a workspace path for builds (e.g., `/Users/build/work/<project>`).

## 7) Sample xcodebuild commands
- Archive (device SDK):
```
xcodebuild \
  -workspace YourApp.xcworkspace \
  -scheme YourScheme \
  -configuration Release \
  -sdk iphoneos \
  -archivePath /Users/build/work/YourApp/YourApp.xcarchive \
  archive \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=YOURTEAMID \
  PROVISIONING_PROFILE_SPECIFIER="YourProfile"
```
- Export IPA:
```
xcodebuild -exportArchive \
  -archivePath /Users/build/work/YourApp/YourApp.xcarchive \
  -exportOptionsPlist /Users/build/work/YourApp/exportOptions.plist \
  -exportPath /Users/build/work/YourApp/export
```
- Example `exportOptions.plist` (ad-hoc):
```
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>ad-hoc</string>
  <key>teamID</key>
  <string>YOURTEAMID</string>
  <key>signingStyle</key>
  <string>manual</string>
  <key>compileBitcode</key>
  <false/>
  <key>stripSwiftSymbols</key>
  <true/>
  <key>destination</key>
  <string>export</string>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
</dict>
</plist>
```

## 8) Fastlane (optional)
- Initialize in `ios/`: `fastlane init` (choose manual or automatic signing).
- Common lanes:
  - `fastlane gym` (builds IPA)
  - `fastlane match` (fetches certs/profiles)
- Configure `Appfile` and `Fastfile` for your team, bundle id, and export method.

## 9) Hardening and hygiene
- Restrict SSH to the build user; use SSH keys only.
- Lock keychains and restrict certificate export permissions.
- Keep Xcode and CLT updated; re-accept license after major updates.
- Ensure sufficient disk space (archives and dSYMs can be large).

## 10) What the Ubuntu-side CLI will do
- Rsync source → `/Users/build/work/<project>` (or rely on a clean Git checkout).
- SSH to run `bundle install`, `pod install`, `xcodebuild archive`, `xcodebuild -exportArchive`.
- SCP back `.xcarchive`, `.ipa`, and dSYMs into `.projects/<project>/outputs/ios/`.
- Stream and save logs under `.projects/<project>/logs/ios-cli-*.log`.

Once this machine is prepared, an `ios-cli.sh` can orchestrate builds remotely in a way consistent with your Android/Flutter CLIs (logs/workspace/outputs). Future work is tracked in `docs/TODO-LATER.md`.

