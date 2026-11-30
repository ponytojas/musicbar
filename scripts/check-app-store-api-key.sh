#!/bin/bash
set -euo pipefail

# Confirms that an App Store Connect team API key authenticates and can see
# the app, before any signing work. Prints only the public key fingerprint,
# the HTTP status and Apple's error code; never the key or the token.
#
# Usage: APP_STORE_CONNECT_KEY_ID=… APP_STORE_CONNECT_ISSUER_ID=… \
#          scripts/check-app-store-api-key.sh AuthKey.p8 [BUNDLE_ID]
key=${1:?Usage: check-app-store-api-key.sh AuthKey.p8 [BUNDLE_ID]}
bundle_id=${2:-com.ponytojas.musicbar}
key_id=${APP_STORE_CONNECT_KEY_ID:?Set APP_STORE_CONNECT_KEY_ID}
issuer=${APP_STORE_CONNECT_ISSUER_ID:?Set APP_STORE_CONNECT_ISSUER_ID}
[[ "$key_id" =~ ^[A-Z0-9]{10}$ ]] || { printf 'Invalid key ID format.\n' >&2; exit 1; }
[[ "$issuer" =~ ^[0-9a-fA-F-]{36}$ ]] || { printf 'Invalid issuer ID format.\n' >&2; exit 1; }

if ! openssl pkey -in "$key" -noout -text_pub 2>/dev/null | grep -qE 'prime256v1|P-256'; then
  printf 'The API key is not a PEM P-256 private key. Store the Base64 of the original .p8 file.\n' >&2
  exit 1
fi
fingerprint=$(openssl pkey -in "$key" -pubout -outform DER | shasum -a 256 | cut -c1-16)
printf 'API key %s, public key SHA-256 %s…\n' "$key_id" "$fingerprint"

b64url() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
header=$(printf '{"alg":"ES256","kid":"%s","typ":"JWT"}' "$key_id" | b64url)
claims=$(printf '{"iss":"%s","iat":%d,"exp":%d,"aud":"appstoreconnect-v1"}' \
  "$issuer" "$now" $((now + 600)) | b64url)
# openssl emits a DER ECDSA signature; JWS ES256 needs the raw 64-byte r||s.
signature=$(printf '%s.%s' "$header" "$claims" \
  | openssl dgst -sha256 -sign "$key" -binary \
  | python3 -c '
import sys
der = sys.stdin.buffer.read()
def read_int(i):
    assert der[i] == 2
    length = der[i + 1]
    return der[i + 2:i + 2 + length].lstrip(b"\0").rjust(32, b"\0"), i + 2 + length
r, i = read_int(2 if der[1] < 0x80 else 3)
s, _ = read_int(i)
sys.stdout.buffer.write(r + s)
' | b64url)

body=$(mktemp)
trap 'rm -f "$body"' EXIT
# The token goes to curl through stdin so it never appears in the process list.
status=$(printf 'header = "Authorization: Bearer %s.%s.%s"\n' "$header" "$claims" "$signature" \
  | curl --silent --show-error --proto '=https' --config - --output "$body" --write-out '%{http_code}' \
    "https://api.appstoreconnect.apple.com/v1/apps?filter%5BbundleId%5D=$bundle_id&fields%5Bapps%5D=bundleId")
python3 - "$body" "$status" "$bundle_id" <<'PY'
import json
import sys

path, status, bundle = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    data = json.load(open(path))
except ValueError:
    data = {}
if status != "200":
    errors = [f'{e.get("code")}: {e.get("title")}' for e in data.get("errors", [])]
    hint = {
        "401": "Key ID, issuer ID and .p8 do not belong together, the key was revoked, or it is an individual key (the upload needs a team key).",
        "403": "The key authenticates but its role cannot read this app.",
    }.get(status, "")
    raise SystemExit(f"App Store Connect API returned HTTP {status}. {'; '.join(errors)} {hint}".strip())
apps = [a["id"] for a in data.get("data", []) if a.get("attributes", {}).get("bundleId") == bundle]
if len(apps) != 1:
    raise SystemExit(f"The API key authenticates but sees no app record for {bundle}.")
print(f"The API key authenticates and sees {bundle} as app {apps[0]}.")
PY
