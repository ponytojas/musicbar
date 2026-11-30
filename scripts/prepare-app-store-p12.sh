#!/bin/bash
set -euo pipefail

# Builds the P12 stored in APPLE_CERTIFICATES_P12_BASE64 from the two
# single-identity exports, then checks it the way publish-app-store.sh does.
# Run it locally. Passwords are read from the terminal and never printed;
# only public certificate hashes and names are shown.
#
# Usage: scripts/prepare-app-store-p12.sh DISTRIBUTION.p12 INSTALLER.p12 \
#          PROFILE.provisionprofile OUTPUT.p12
if [[ $# -ne 4 ]]; then
  sed -n '9,10p' "$0" | sed 's/^# //' >&2
  exit 64
fi
distribution_p12=$1
installer_p12=$2
profile=$3
output=$4
for file in "$distribution_p12" "$installer_p12" "$profile"; do
  [[ -f "$file" ]] || { printf 'Missing file: %s\n' "$file" >&2; exit 1; }
done
if [[ -e "$output" ]]; then
  printf 'Refusing to overwrite %s.\n' "$output" >&2
  exit 1
fi

umask 077
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/musicbar-p12.XXXXXX")
cleanup() {
  for keychain in "$work_dir"/*.keychain-db; do
    [[ -e "$keychain" ]] && security delete-keychain "$keychain" >/dev/null 2>&1
  done
  rm -rf "$work_dir"
}
trap cleanup EXIT

security cms -D -i "$profile" -o "$work_dir/profile.plist"
read -r team app_certificate < <(python3 - "$work_dir/profile.plist" <<'PY'
import hashlib
import plistlib
import sys

with open(sys.argv[1], "rb") as file:
    profile = plistlib.load(file)
certificates = profile.get("DeveloperCertificates", [])
assert len(certificates) == 1, "Expected one distribution certificate in the profile"
print(profile["TeamIdentifier"][0], hashlib.sha1(certificates[0]).hexdigest().upper())
PY
)
if [[ ! "$team" =~ ^[A-Z0-9]{10}$ || ! "$app_certificate" =~ ^[A-F0-9]{40}$ ]]; then
  printf 'Could not read the team and certificate from the profile.\n' >&2
  exit 1
fi
printf 'Profile team %s expects distribution certificate SHA-1 %s.\n' "$team" "$app_certificate"

new_keychain() {
  local path="$work_dir/$1.keychain-db" password
  password=$(openssl rand -base64 32)
  security create-keychain -p "$password" "$path"
  security unlock-keychain -p "$password" "$path"
  printf '%s' "$path"
}

# Prints the identity lines and fails unless they are exactly the profile's
# distribution identity plus one installer identity for the same team.
check_identities() {
  local identities
  identities=$(security find-identity -p basic "$1" \
    | grep -E '^[[:space:]]+[0-9]+\) [A-F0-9]{40} ' | sort -u -k2,2)
  printf '%s\n' "$identities"
  awk -v app="$app_certificate" -v team="($team)" '
    $2 == app { found_app=1; next }
    /3rd Party Mac Developer Installer:|Mac Installer Distribution:/ && index($0, team) { installers++; next }
    { other++ }
    END { exit !(found_app && installers == 1 && !other) }
  ' <<< "$identities" || {
    printf 'Expected exactly the profile distribution identity and one %s installer identity.\n' "$team" >&2
    return 1
  }
}

read -rsp 'Password for the distribution P12: ' distribution_password; echo
read -rsp 'Password for the installer P12 (empty to reuse): ' installer_password; echo
installer_password=${installer_password:-$distribution_password}
read -rsp 'New password for the combined P12: ' output_password; echo
read -rsp 'Repeat the new password: ' repeated_password; echo
if [[ -z "$output_password" || "$output_password" != "$repeated_password" ]]; then
  printf 'The new passwords are empty or do not match.\n' >&2
  exit 1
fi
unset repeated_password

source_keychain=$(new_keychain source)
security import "$distribution_p12" -k "$source_keychain" -f pkcs12 \
  -P "$distribution_password" -T /usr/bin/security >/dev/null
security import "$installer_p12" -k "$source_keychain" -f pkcs12 \
  -P "$installer_password" -T /usr/bin/security >/dev/null
unset distribution_password installer_password
printf 'Source identities:\n'
check_identities "$source_keychain"

security export -k "$source_keychain" -t identities -f pkcs12 \
  -P "$output_password" -o "$work_dir/combined.p12" >/dev/null

# Re-import the result into a fresh keychain, as the runner does.
check_keychain=$(new_keychain check)
security import "$work_dir/combined.p12" -k "$check_keychain" -f pkcs12 \
  -P "$output_password" >/dev/null
unset output_password
printf 'Identities in the new P12:\n'
check_identities "$check_keychain"

mv "$work_dir/combined.p12" "$output"
printf 'Wrote %s (SHA-256 %s).\n' "$output" "$(shasum -a 256 "$output" | cut -c1-64)"
