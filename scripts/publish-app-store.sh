#!/bin/bash
set -euo pipefail

# Runs only on an ephemeral GitHub-hosted macOS runner. All signing material
# is removed on exit, including when Xcode or Apple's upload service fails.
required=(VERSION BUILD_NUMBER APPLE_TEAM_ID APPLE_CERTIFICATES_P12_BASE64
  APPLE_CERTIFICATES_PASSWORD APPLE_PROVISIONING_PROFILE_BASE64
  APP_STORE_CONNECT_PRIVATE_KEY_BASE64 APP_STORE_CONNECT_KEY_ID
  APP_STORE_CONNECT_ISSUER_ID RUNNER_TEMP)
for name in "${required[@]}"; do
  if [[ -z "${!name:-}" ]]; then
    printf 'Missing required variable %s\n' "$name" >&2
    exit 1
  fi
done
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,8}$ ]]
[[ "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]
[[ "$APP_STORE_CONNECT_KEY_ID" =~ ^[A-Z0-9]{10}$ ]]
[[ "$APP_STORE_CONNECT_ISSUER_ID" =~ ^[0-9a-fA-F-]{36}$ ]]

umask 077
work_dir=$(mktemp -d "$RUNNER_TEMP/musicbar-release.XXXXXX")
keychain="$work_dir/signing.keychain-db"
profile_path=""
cleanup() {
  if [[ -n "$profile_path" ]]; then
    rm -f "$profile_path"
  fi
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

printf '%s' "$APPLE_CERTIFICATES_P12_BASE64" | base64 -D > "$work_dir/certificates.p12"
printf '%s' "$APPLE_PROVISIONING_PROFILE_BASE64" | base64 -D > "$work_dir/profile.provisionprofile"
printf '%s' "$APP_STORE_CONNECT_PRIVATE_KEY_BASE64" | base64 -D > "$work_dir/AuthKey.p8"
unset APPLE_CERTIFICATES_P12_BASE64 APPLE_PROVISIONING_PROFILE_BASE64 APP_STORE_CONNECT_PRIVATE_KEY_BASE64
# Fail before signing if the upload credential cannot authenticate.
scripts/check-app-store-api-key.sh "$work_dir/AuthKey.p8" com.ponytojas.musicbar
security cms -D -i "$work_dir/profile.provisionprofile" -o "$work_dir/profile.plist"

profile_certificate="$work_dir/profile-certificate.cer"
profile_metadata=$(python3 - "$work_dir/profile.plist" "$APPLE_TEAM_ID" "$profile_certificate" <<'PY'
import datetime
import hashlib
import plistlib
import re
import sys

with open(sys.argv[1], "rb") as file:
    profile = plistlib.load(file)
team = sys.argv[2]
entitlements = profile.get("Entitlements", {})
assert team in profile.get("TeamIdentifier", []), "Profile team does not match"
assert entitlements.get("com.apple.application-identifier") == f"{team}.com.ponytojas.musicbar", "Profile App ID does not match"
assert entitlements.get("com.apple.developer.team-identifier") == team, "Profile entitlement team does not match"
assert not entitlements.get("com.apple.security.get-task-allow", False), "Profile permits debugging"
assert "ProvisionedDevices" not in profile and not profile.get("ProvisionsAllDevices", False), "Expected an App Store distribution profile"
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
assert profile["ExpirationDate"] > now, "Profile has expired"
uuid = profile["UUID"]
assert re.fullmatch(r"[A-Fa-f0-9-]{36}", uuid), "Invalid profile UUID"
certificates = profile.get("DeveloperCertificates", [])
assert len(certificates) == 1, "Expected one distribution certificate in the profile"
with open(sys.argv[3], "wb") as file:
    file.write(certificates[0])
print(uuid, hashlib.sha1(certificates[0]).hexdigest().upper())
PY
)
read -r profile_uuid app_certificate <<< "$profile_metadata"
printf 'Provisioning profile %s expects distribution certificate SHA-1 %s.\n' \
  "$profile_uuid" "$app_certificate"

profile_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profile_dir"
profile_path="$profile_dir/$profile_uuid.provisionprofile"
if [[ -e "$profile_path" ]]; then
  printf 'The provisioning profile already exists on this runner.\n' >&2
  profile_path=""
  exit 1
fi
cp "$work_dir/profile.provisionprofile" "$profile_path"

keychain_password=$(openssl rand -base64 32)
security create-keychain -p "$keychain_password" "$keychain"
security set-keychain-settings -lut 3600 "$keychain"
security unlock-keychain -p "$keychain_password" "$keychain"

# Both App Store signing identities chain through Apple WWDR G3. The temporary
# keychain cannot rely on intermediates from the runner's login keychain.
intermediate="$work_dir/AppleWWDRCAG3.cer"
curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
  --output "$intermediate" https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer
printf '%s  %s\n' dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f "$intermediate" | shasum -a 256 --check
security import "$intermediate" -k "$keychain"
security import "$work_dir/certificates.p12" -k "$keychain" \
  -P "$APPLE_CERTIFICATES_PASSWORD" -T /usr/bin/codesign \
  -T /usr/bin/productbuild -T /usr/bin/productsign
unset APPLE_CERTIFICATES_PASSWORD
rm -f "$work_dir/certificates.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
  -k "$keychain_password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain"

identities=$(security find-identity -p basic "$keychain")
if ! awk -v expected="$app_certificate" '$2 == expected { found=1 } END { exit !found }' <<< "$identities"; then
  if security find-certificate -a -Z "$keychain" | awk -v expected="$app_certificate" '
    $1 == "SHA-1" && $3 == expected { found=1 } END { exit !found }
  '; then
    printf 'The P12 contains the profile certificate, but the runner could not pair it with a private key.\n' >&2
  else
    printf 'The P12 does not contain the application certificate named in the provisioning profile.\n' >&2
  fi
  # Certificate hashes and names are public; listing them identifies the wrong export.
  printf 'Identities found in the P12:\n' >&2
  grep -E '^[[:space:]]+[0-9]+\) [A-F0-9]{40} ' <<< "$identities" | sort -u >&2 || true
  exit 1
fi

# Validate the profile certificate against the pinned intermediate and the
# system trust anchors separately from the keychain's identity filtering.
security verify-cert -L -N -p codeSign -c "$profile_certificate" -c "$intermediate"
printf 'The P12 contains the application signing identity and its certificate chain validates.\n'

installer_certificate=$(awk -v team="$APPLE_TEAM_ID" '
  /3rd Party Mac Developer Installer:|Mac Installer Distribution:/ && index($0, "(" team ")") { print $2 }
' <<< "$identities" | sort -u)
if [[ ! "$installer_certificate" =~ ^[A-F0-9]{40}$ ]]; then
  printf 'Expected one Mac Installer Distribution identity for the publishing team in the P12.\n' >&2
  exit 1
fi

# The secrets above stay private inside the 0700 work directory. Build with the
# default umask: under 077 the signing copies the profile and CodeResources as
# 0600, which become root-only after installation and Apple rejects (90255).
umask 022
archive="$work_dir/MusicBar.xcarchive"
xcodebuild archive -project MusicBar.xcodeproj -scheme MusicBar \
  -configuration Release -archivePath "$archive" \
  ARCHS="arm64 x86_64" MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" DEVELOPMENT_TEAM="$APPLE_TEAM_ID" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$app_certificate" \
  PROVISIONING_PROFILE_SPECIFIER="$profile_uuid"
scripts/verify-app-store-archive.sh "$archive" "$VERSION" "$BUILD_NUMBER" --signed
codesign -d --extract-certificates="$work_dir/signing-cert" \
  "$archive/Products/Applications/MusicBar.app" 2>/dev/null
python3 - "$work_dir/profile.plist" "$work_dir/signing-cert0" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "rb") as file:
    profile = plistlib.load(file)
with open(sys.argv[2], "rb") as file:
    certificate = file.read()
if certificate not in profile.get("DeveloperCertificates", []):
    raise SystemExit("The signing certificate does not match the distribution profile")
PY
ditto "$archive/dSYMs" "$RUNNER_TEMP/MusicBar-dSYMs"

python3 - "$work_dir/ExportOptions.plist" "$APPLE_TEAM_ID" "$profile_uuid" "$app_certificate" "$installer_certificate" <<'PY'
import plistlib
import sys

options = {
    "method": "app-store-connect",
    "destination": "export",
    "signingStyle": "manual",
    "signingCertificate": sys.argv[4],
    "installerSigningCertificate": sys.argv[5],
    "teamID": sys.argv[2],
    "provisioningProfiles": {"com.ponytojas.musicbar": sys.argv[3]},
    "manageAppVersionAndBuildNumber": False,
    "uploadSymbols": True,
}
with open(sys.argv[1], "wb") as file:
    plistlib.dump(options, file)
PY
xcodebuild -exportArchive -archivePath "$archive" \
  -exportPath "$work_dir/export" -exportOptionsPlist "$work_dir/ExportOptions.plist"
shopt -s nullglob
packages=("$work_dir/export/"*.pkg)
if [[ ${#packages[@]} -ne 1 ]]; then
  printf 'Expected one exported App Store package, found %s.\n' "${#packages[@]}" >&2
  exit 1
fi
package=${packages[0]}
pkgutil --check-signature "$package"
pkgutil --expand-full "$package" "$work_dir/package-contents"
unreadable=$(find "$work_dir/package-contents" -path '*/Payload*' ! -perm -o+r)
if [[ -n "$unreadable" ]]; then
  printf 'The package contains files that other users cannot read:\n%s\n' "$unreadable" >&2
  exit 1
fi

printf 'Uploading Tiny Music Bar %s (%s), commit %s, workflow run %s.\n' \
  "$VERSION" "$BUILD_NUMBER" "${GITHUB_SHA:-unknown}" "${GITHUB_RUN_ID:-unknown}"
xcrun altool --upload-package "$package" --wait \
  --api-key "$APP_STORE_CONNECT_KEY_ID" --api-issuer "$APP_STORE_CONNECT_ISSUER_ID" \
  --p8-file-path "$work_dir/AuthKey.p8"
printf 'Upload completed. Check App Store Connect for build processing and TestFlight availability.\n'
