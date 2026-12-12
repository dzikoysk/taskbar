# Release checks

## Before sharing source

1. Confirm the project name and bundle identifier for distribution. Keep the identifier stable across updates.
2. Select an open-source license, include its full text and confirm the copyright holder. Set up a private reporting channel and link it from SECURITY.md.
3. Review the exact files to publish. Exclude local settings, usage data, signing material, build output and backups. Test a clean copy containing only the reviewed source.
4. Run all three checks in the README on Apple Silicon. Verify the app launches with no permissions and the two usage indicators disabled.
5. Update the version and build number in Resources/Info.plist for each release.

## Build a distribution candidate

The normal build is for local use. For distribution outside the Mac App Store, follow Apple's [notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Use a Developer ID Application certificate. The distribution build requires an explicit fingerprint, uses a secure timestamp and hardened runtime, and leaves the local app in place. The only configured [Apple Events entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events) supports Spotify control.

```sh
export TASKBAR_DISTRIBUTION_IDENTITY='<40-character Developer ID Application fingerprint>'
bash Scripts/build-app.sh --distribution
cd dist/distribution
codesign --verify --strict --verbose=2 Taskbar.app
codesign -dvv --xml --entitlements - Taskbar.app
```

Check the team, identity, identifier, timestamp, runtime flag and entitlements. Stop if anything differs from the intended release. Signing a candidate does not submit it to Apple.

## Notarize and verify

Use a fresh release directory with no old ZIP files. Configure a Keychain profile for Apple's [notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow). The submit command uploads a copy to Apple.

```sh
ditto -c -k --keepParent Taskbar.app submission.zip
xcrun notarytool submit submission.zip --keychain-profile "Taskbar" --wait
```

Continue only after Apple returns **Accepted**. Investigate warnings and errors in the submission log. Staple the ticket to the app and create a fresh archive for users.

```sh
xcrun stapler staple Taskbar.app
xcrun stapler validate Taskbar.app
codesign --verify --strict --verbose=2 Taskbar.app
spctl --assess --type execute --verbose=4 Taskbar.app
ditto -c -k --keepParent Taskbar.app Taskbar-macOS-arm64.zip
shasum -a 256 Taskbar-macOS-arm64.zip
```

Test the final downloaded archive on a clean Mac with Gatekeeper enabled. Publish only the verified final archive and checksum.

## Desktop smoke test

- Check window switching, minimizing, restoring, closing, reordering and Show Desktop with disposable windows. Test hover previews with permission off and on. Turn thumbnails off and verify old images disappear.
- Change each theme and tray option. Test both Command keys alone and with shortcuts. Pin an app twice using different menus and check that each pin works independently. Try icon-only and exclusion, restart, then restore the app.
- Move two windows of the same app to different screens. Change the main display with a window minimized, then disconnect and reconnect a screen. Confirm the pinned tray, drawer and popups appear only on the main display.
- Exercise previously installed and first-run paths. Verify that upgrading a signed build preserves the intended app identity and user preferences. Confirm uninstall instructions on a separate test account.
