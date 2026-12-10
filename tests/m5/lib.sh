# Shared helpers for the M5 live tests. Source it; needs curl, jq, python3.
# Passwords and TOTP seeds are read from ~/.sentinelcloud/keycloak/users.json (never printed).
USERS_FILE="$HOME/.sentinelcloud/keycloak/users.json"
CA="$HOME/.sentinelcloud/sentinel-root-ca.crt"
KC="https://auth.localhost:8443"
TOKEN_URL="$KC/realms/sentinel/protocol/openid-connect/token"
# WSL does not resolve *.localhost (browsers on Windows do): pin the names to the local Traefik port.
CURL=(curl -s --cacert "$CA" --resolve auth.localhost:8443:127.0.0.1 --resolve hr.localhost:8443:127.0.0.1
      --resolve hr-dev.localhost:8443:127.0.0.1 --resolve vault.localhost:8443:127.0.0.1)

secret_of() { jq -r --arg u "$1" --arg k "$2" '.[$u][$k] // empty' "$USERS_FILE"; }

# RFC 6238 TOTP (SHA-1, 6 digits, 30 s) from the user's stored seed.
totp() {
  python3 - "$(secret_of "$1" totp_secret)" "${2:-0}" <<'PY'
import hmac, hashlib, struct, sys, time
key, skew = sys.argv[1].encode(), int(sys.argv[2])
c = int(time.time()) // 30 + skew
h = hmac.new(key, struct.pack(">Q", c), hashlib.sha1).digest()
o = h[-1] & 0x0F
print(f"{(struct.unpack('>I', h[o:o + 4])[0] & 0x7FFFFFFF) % 1000000:06d}")
PY
}

# token_response <user> [otp|none] -> raw JSON from the token endpoint (password over stdin via curl -d @-)
token_response() {
  local user=$1 otp=${2:-auto} body
  body="grant_type=password&client_id=hr-test-cli&scope=openid&username=$(jq -rn --arg v "$user" '$v|@uri')"
  body+="&password=$(secret_of "$user" password | jq -Rr '@uri')"
  if [ "$otp" = auto ] && [ -n "$(secret_of "$user" totp_secret)" ]; then otp=$(totp "$user"); fi
  if [ "$otp" != none ] && [ "$otp" != auto ]; then body+="&totp=$otp"; fi
  printf %s "$body" | "${CURL[@]}" -X POST "$TOKEN_URL" -H 'Content-Type: application/x-www-form-urlencoded' -d @-
}

# token <user>: an access token, reused while valid. Keycloak rejects a TOTP code that was already used
# (replay protection), so MFA users cannot log in twice inside one 30-second window.
TOKEN_CACHE="${TMPDIR:-/tmp}/sentinel-m5-tokens-$(id -u)"
token() {
  local user=$1 f t
  (umask 077; mkdir -p "$TOKEN_CACHE")
  f="$TOKEN_CACHE/$user"
  if [ -s "$f" ] && [ "$(claims '.exp' < "$f")" -gt $(( $(date +%s) + 30 )) ]; then cat "$f"; return; fi
  for _ in 1 2; do
    t=$(token_response "$user" | jq -r '.access_token // empty')
    [ -n "$t" ] && { (umask 077; printf %s "$t" > "$f"); printf %s "$t"; return; }
    sleep $(( 31 - $(date +%s) % 30 ))   # code already used in this window: wait for the next one
  done
}

# b64url segment N of a JWT on stdin, decoded (1 = header, 2 = claims)
jwt_part() { local p; p=$(cut -d. -f"$1" | tr '_-' '/+'); while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done; printf %s "$p" | base64 -d; }
claims() { jwt_part 2 | jq -c "${@:-.}"; }
