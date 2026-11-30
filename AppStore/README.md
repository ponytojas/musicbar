# Tiny Music Bar on TestFlight

The [Upload to TestFlight workflow](../.github/workflows/app-store.yml) builds the commit selected on `main`, tests it, verifies an unsigned universal archive, and waits for approval of the `app-store` deployment. It then signs and validates the archive, exports a signed macOS package and delivers it to App Store Connect. The build is eligible for later App Review. App Store Connect controls TestFlight group access, submission to App Review and public release.

Pull requests and pushes to `main` also exercise the store archive through [CI](../.github/workflows/ci.yml) without Apple credentials. The [GitHub ZIP release](../.github/workflows/release.yml) is separately triggered by version tags.

## One-time setup

1. In Apple Developer, register the explicit macOS App ID `com.ponytojas.musicbar` under the publishing team. Create its macOS app record in App Store Connect and accept the applicable Apple agreements.
2. Obtain an **Apple Distribution** signing identity and a **Mac Installer Distribution** signing identity. Create a **Mac App Store Connect** distribution provisioning profile for that App ID and select that Apple Distribution certificate. Export each identity with its private key to a password-protected PKCS#12 (`.p12`), then combine them with `scripts/prepare-app-store-p12.sh DISTRIBUTION.p12 INSTALLER.p12 PROFILE.provisionprofile OUTPUT.p12`. The script reads passwords from the terminal and writes the output only when it contains exactly the profile's distribution identity and one installer identity for the same team. A Developer ID identity cannot sign a Mac App Store build.
3. In App Store Connect → Users and Access → Integrations, create a **team** App Store Connect API key with the **Developer** role. Save the `.p8`, Key ID and Issuer ID. The team key can access apps across that Apple team within its role. The workflow uses a team key because it authenticates the upload with an Issuer ID. It uses the already-issued signing identities and profile for signing.
4. In the repository settings, use the [`app-store` environment](https://github.com/ponytojas/musicbar/settings/environments). Configure its deployment branches to allow only `main` and require an owner approval. Add the following **environment secrets**. Keep the original files and passwords in secure storage.

| Environment secret | Value |
| --- | --- |
| `APPLE_TEAM_ID` | Apple Developer Team ID |
| `APPLE_CERTIFICATES_P12_BASE64` | Base64 of the combined signing identities |
| `APPLE_CERTIFICATES_PASSWORD` | Password used to export the `.p12` |
| `APPLE_PROVISIONING_PROFILE_BASE64` | Base64 of the Mac App Store distribution profile |
| `APP_STORE_CONNECT_KEY_ID` | Key ID of the team API key |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID from App Store Connect |
| `APP_STORE_CONNECT_PRIVATE_KEY_BASE64` | Base64 of the team API key `.p8` |

On macOS, `base64 -i /path/to/file | pbcopy` copies a file's Base64 to the clipboard without printing it. Paste it directly into the relevant GitHub environment secret. Base64 is an encoding. Clear the clipboard after adding each value and keep these files out of the checkout. When a key, certificate or profile is replaced, update the corresponding secrets together and revoke compromised credentials at the source.

[Apple distribution profiles](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/) · [App Store Connect API keys](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api) · [GitHub environment secrets](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments)

## Upload a build

1. Merge the reviewed release commit into `main` and wait for CI. In Actions → **Upload to TestFlight** → **Run workflow**, select `main` and enter the marketing version as `X.Y.Z` and an unused, increasing build number. If Apple may already have received a failed or interrupted run, check the upload history and use a new build number for a fresh run.
2. Check the commit and the validation job, then approve the `app-store` deployment. The workflow records the commit, run, version and build number and keeps dSYMs for 90 days.
3. In App Store Connect → Tiny Music Bar → TestFlight, confirm processing, complete any export compliance questions, and assign the exact build to an internal test group. Install it and verify player controls, Automation, audio capture, notifications and the fallback when permissions are declined.
4. For public release, complete the listing and privacy details and select the tested build in App Store Connect. The [privacy policy](https://github.com/ponytojas/musicbar/blob/main/PRIVACY.md) and [support contact](https://github.com/ponytojas/musicbar/blob/main/PRIVACY.md#support) are public. Include a reproducible playback route and setup instructions in App Review notes. Choose manual release if the version should wait for an owner decision after approval.

[Apple build uploads](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/) · [TestFlight](https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/)

## Verify locally without Apple credentials

```sh
xcodebuild archive -project MusicBar.xcodeproj -scheme MusicBar \
  -configuration Release -archivePath build/MusicBar-store.xcarchive \
  CODE_SIGNING_ALLOWED=NO ARCHS="arm64 x86_64" \
  MARKETING_VERSION=1.2.3 CURRENT_PROJECT_VERSION=123
scripts/verify-app-store-archive.sh build/MusicBar-store.xcarchive 1.2.3 123
```

The TestFlight workflow uses `macos-26-intel` and produces a universal archive for Intel and Apple silicon. CI validates the same archive on `macos-26`. Both workflows select Xcode 26.6. If the hosted images remove that version, update its path and rerun the unsigned archive before uploading.
