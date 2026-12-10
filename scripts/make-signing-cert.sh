#!/bin/zsh
# Creates a self-signed code-signing identity in the login keychain so every build has the
# same signature and macOS privacy permissions (Input Monitoring, notifications) survive rebuilds.
# The private key goes straight into the keychain; temporary files are deleted.
set -euo pipefail

NAME="${1:-BTBattery Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
VALID_DAYS=3650

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "Identity '$NAME' already exists."
  exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
P12_PASS=$(openssl rand -hex 16)

cat > "$WORK/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days "$VALID_DAYS" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null
# Legacy PBE so macOS `security` can read the bundle.
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -name "$NAME" -out "$WORK/identity.p12" -passout "pass:$P12_PASS"

# No -T: codesign must ask for the key on each build. Pre-trusting codesign would let any program
# running as this user sign itself as local.btbattery and inherit the app's privacy permissions.
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS"
echo "Created identity '$NAME'."
