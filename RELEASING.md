# Release checks

## Before sharing source

1. Confirm the project name and bundle identifier for distribution. Keep the identifier stable across updates.
2. Check the MIT license and confirm the copyright holder. Set up a private reporting channel and link it from SECURITY.md.
3. Review the exact files to publish. Exclude local settings, usage data, signing material, build output and backups. Test a clean copy containing only the reviewed source.
4. Run all four [development checks](#rebuilding-and-checks) on Apple Silicon. Verify the app launches with no permissions and the two usage indicators disabled.
5. For website changes, run `node Tests/WebsiteChecks.cjs` with Playwright and Chrome installed. Compare the rendered desktop and phone layouts with the native controls. Check the clock separately from the meeting badge, inspect toolbar alignment at high zoom, and try the guide examples before refreshing `docs/preview.png`.
6. Update the version and build number in Resources/Info.plist for each release.

## GitHub Releases without a paid Apple account

GitHub releases use a dedicated self-signed app certificate and a separate Sparkle Ed25519 key. Taskbar has no Developer ID signature or Apple notarization. Test the first downloaded copy on another Mac with Gatekeeper enabled. Explain the [first-launch warning](https://support.apple.com/en-us/102445) to recipients. Never instruct people to disable Gatekeeper or install a signing certificate.

A clean build needs network access to fetch SwiftTerm and the dependencies pinned in `Package.resolved`. SwiftPM reuses its local cache on later builds. `--updates` additionally downloads [Sparkle 2.10.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.10.1), checks its pinned SHA-256 digest and includes its license. Only the separate updater executable loads Sparkle. The main executable retains hardened runtime and library validation. The updater helper has an ad hoc signature and no Taskbar entitlements.

### Keep the keys safe

- Reuse your local app signing certificate for development. The release script signs a separate copy with the Taskbar Release identity. The first update from an ad hoc build (through 0.4.0) or a development build changes the signing identity. If access stops working, remove only the affected Taskbar entry in Privacy & Security, add the installed copy and reopen it.
- Keep the Taskbar Release private key in Keychain and maintain an encrypted offline backup of the identity. Only the public certificate is embedded in the app. `Scripts/release-signature.sh` pins its fingerprint and verifies the designated requirement for both ZIP and DMG packaging. Losing or replacing this identity can require users to grant permissions again. Forks must replace the fingerprint and bundle identifier with their own.
- The owner keeps the Sparkle private key in the login Keychain under account `io.taskbar.app.updates`. Only its public key belongs in `Resources/Updates.plist`. Make a secure offline backup before the first release. Losing this key requires a new manual install for this distribution.
- A fork needs its own bundle identifier, signing key, repository URLs and update account. The official Sparkle tool `bin/generate_keys --account <account>` creates the key. To unpack the verified tools, run `bash Scripts/sparkle.sh .build/sparkle-tools` once with a fresh destination. Never commit or upload a private key.

### Prepare a stable release

1. Set a numeric version such as `0.1.0` and increment the integer `CFBundleVersion` in `Resources/Info.plist`. Use a single increasing build sequence across **all** stable and beta versions. Check it against both published feeds. Sparkle compares build numbers. A new marketing version alone is insufficient.
2. Run the tests and quit both Files and Taskbar before building. The release script signs the embedded Files app before signing Taskbar. Run the following in a reviewed checkout.

```sh
bash Scripts/build-app.sh --updates
bash Scripts/release.sh stable
```

Append a Markdown file path to the second command to embed release notes. The script snapshots the app, checks its signature and update settings, builds the ZIP, generates a signed appcast, and verifies both signatures. It writes the ZIP, SHA-256 checksum and `appcast.xml` to `dist/releases/<version>-<build>-stable/`. It never uploads anything. Avoid publishing partially generated outputs or reusing an existing tag.

3. Build the drag-and-drop installer from the verified ZIP. The Python environment is only needed on the packaging Mac. Use the actual version and build in place of this example.

```sh
python3 -m venv .build/dmg-env
.build/dmg-env/bin/pip install dmgbuild==2.0.0 ds_store==1.3.4 mac_alias==2.2.4
bash Scripts/installer.sh dist/releases/0.1.0-2-stable/Taskbar-0.1.0-2-macOS-arm64.zip
```

Open the DMG on a test Mac and verify the Applications shortcut, layout and first launch. Test opening the Files window from the taskbar popup and from its optional Applications shortcut with Taskbar closed. Verify the shortcut after updating Taskbar in place. The DMG is the primary manual download. Sparkle still uses the ZIP.

4. On GitHub, create a draft release tagged `v<version>` for the reviewed commit. Attach the DMG, ZIP, both SHA-256 files and appcast.xml **unchanged**. Check that the signed enclosure URL matches the ZIP asset name and tag. Publish it as the latest stable release when ready.
5. Verify that `https://github.com/dzikoysk/taskbar/releases/latest/download/appcast.xml` and its ZIP can be fetched anonymously. Private GitHub assets require authentication. Until they are public, share the ZIP manually. The app carries no GitHub credentials.
6. If offering Beta, replace the rolling beta release's `appcast.xml` with the same signed stable feed when stable supersedes beta. Its ZIP URL stays pinned to the stable tag.

### GitHub release notes

Use the [Reposilite release format](https://github.com/dzikoysk/reposilite/releases/tag/3.6.9) for the GitHub description. Replace the placeholders below. Link each change to its commit, include issue or PR links when available, and put any upgrade instructions under the affected change. Check the [public sponsor list](https://github.com/sponsors/dzikoysk) for each release.

Pass only the Changes section to `Scripts/release.sh` for Sparkle. Editing the GitHub description later leaves the signed feed unchanged.

```markdown
**Changes**

- [What changed for users](https://github.com/dzikoysk/taskbar/commit/COMMIT)
  - Any action users need to take.

**Sponsors**

Thanks to everyone who supported me this month :yellow_heart:

| | |
| --- | --- |
| [Active GitHub Sponsors](https://github.com/sponsors/dzikoysk) | [NAME](https://github.com/LOGIN) |

**Minimal requirements**

- macOS 26 or later
- Apple silicon (arm64)

**Downloads**

- [Taskbar VERSION for Mac (DMG)](DMG_URL) · [SHA-256](DMG_CHECKSUM_URL)
- [Taskbar VERSION for Mac (ZIP)](ZIP_URL) · [SHA-256](ZIP_CHECKSUM_URL)

Open the DMG and drag Taskbar to Applications. Taskbar is self-signed and has no Apple notarization. See the [installation guide](https://taskbar.dzikoysk.net/guide.html#install) for first launch. macOS may ask you to grant permissions again after an update.

Already using a GitHub release? Choose **Check for Updates** from Taskbar’s menu bar icon to get the latest stable version.
```

### Optional beta channel

Run `bash Scripts/release.sh beta` with a higher build number. Upload the uniquely named ZIP and checksum first to a rolling GitHub prerelease tagged `beta`, then replace its `appcast.xml`. Keep old ZIPs available for pending downloads. The beta channel uses `releases/download/beta/appcast.xml` and accepts beta and stable entries. It only sees what you publish to that feed. All new installs default to Stable, even from a beta archive. Switching channels does not downgrade an installed version or cancel an update already staged for quit.

### Test before sharing

Use a disposable checkout for two test builds. Use a separate macOS test account so production extensions, credentials and shortcuts stay out of the rehearsal. In the disposable checkout only, replace both `io.taskbar.app` and `io.taskbar.files` with separate test identifiers throughout `Resources`, `Sources` and `Scripts`. This includes the helper’s defaults suite, notification names, replacement checks and the two ends of the Files connection. Verify both built Info.plists before launching. Keep the release certificate fingerprint. Set the test feed base and Sparkle account in `Scripts/release.sh` and the matching feed URLs and public key in `Resources/Updates.plist`. Never publish those builds.

Verify a fresh install makes no update requests. Exercise manual checking, automatic notification, installation on quit and relaunch. Check that changing a signed ZIP or feed breaks verification and leaves the current app intact. On a second Mac, grant Accessibility and Screen Recording to the first build. After Sparkle relaunches the second build, verify the build number, switch a window and check a live preview without refreshing either grant. Never modify a ZIP, XML or release notes after signing.

## Desktop smoke test

- On a fresh account, open the app from Applications. Verify one Open at Login entry and sign out and back in. Disable it in Behavior, relaunch and confirm it stays off. Repeat after disabling it in System Settings. Check that updating preserves the choice.

- Check window switching, minimizing, restoring, closing, reordering and Show Desktop with disposable windows. Test hover previews with permission off and on. Turn thumbnails off and verify old images disappear.
- Change each theme and tray option. Test both Command keys alone and with shortcuts. Pin an app twice using different menus and check that each pin works independently. Try icon-only and exclusion, restart, then restore the app.
- Move two windows of the same app to different screens. Change the main display with a window minimized, then disconnect and reconnect a screen. Verify the default main-only controls and change each placement. Check that popups open on the display where you click.
- Exercise previously installed and first-run paths. Verify that upgrading a signed build preserves the intended app identity and user preferences. Confirm uninstall instructions on a separate test account.

### Live window checks

Run the signed Taskbar build with Accessibility granted. Compile the disposable window app from the repository root.

```sh
mkdir -p .build
swiftc -swift-version 6 -parse-as-library Tests/LiveWindows.swift -o .build/live-windows
.build/live-windows --space
.build/live-windows
```

- Use `--space` with one display and window fitting enabled. It briefly fills the desktop, enters a full-screen Space and returns. It checks the 32-point clearance, panel visibility and restoration. Leave focus on the test window until the command exits.
- Run without arguments for twelve sample windows. Enable window numbers, arrange QA 1, 2, 3 and 12 in the corresponding slots, then focus a different window. Hold Command, press 1, wait two seconds, then press 2 and 3. Verify QA 1 → QA 12 → QA 3 in the log while Command remains held. Release Command between ⌘1 and ⌘2 to verify the reset. This part requires physical keyboard input.
- Check the minimized QA 9 thumbnail and two differently colored open windows. In a second desktop Space, check that Show Desktop and Restore leave windows on the original desktop alone. The fixture logs its own window states and exits after ten minutes. To end early, return to the terminal running it and press Control-C.

## Rebuilding and checks

Quit the running copy before rebuilding. To keep a consistent signing identity, put its 40-character certificate fingerprint in `~/Library/Application Support/Taskbar/signing-identity.sha1`. The private key remains in Keychain. Without an identity the script uses ad hoc signing on a fresh install. An explicit `TASKBAR_SIGN_IDENTITY` overrides the saved identity, including `-` for ad hoc signing. Changing identities or rebuilding an ad hoc app can require renewed permissions.

If access stops working, confirm the path of your running copy. In **Privacy & Security**, refresh only that copy's entry in the affected permission list and reopen Taskbar. A Keychain prompt during packaging controls access to the signing key separately.

```sh
bash Scripts/check.sh
bash Scripts/check.sh --desktop
bash Scripts/check-package.sh
bash Scripts/check-package.sh --updates
```

The first command builds and tests routing, window identity, layout, preview matching and usage parsing. The desktop variant adds temporary panels and exercises settings, shortcuts and the launcher on a logged-in Mac. The package check builds in an isolated directory using ad hoc signing and tests recovery from errors.

Review [Security and privacy](SECURITY.md) before distributing a build.

## Website

Open `docs/index.html` in your browser for the interactive demo and `docs/guide.html` for the user guide.

The site runs directly from `docs/`. To publish it with [GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site), choose **Settings → Pages → Deploy from a branch**, select **main** and **/docs**, then save. No build command or custom domain is required.
