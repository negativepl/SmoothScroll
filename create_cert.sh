#!/bin/bash
# Creates a self-signed code-signing identity "SmoothScroll Dev" in the login keychain.
# Signing with a stable identity (instead of ad-hoc) keeps the Accessibility permission
# across rebuilds, because macOS ties it to the signing certificate, not the binary hash.
set -e

NAME="SmoothScroll Dev"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$NAME"; then
    echo "Identity '$NAME' already exists."
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
subjectKeyIdentifier = hash
CNF

echo "Generating certificate..."
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/cert.cnf" 2>/dev/null

# Legacy PKCS#12 algorithms: the macOS keychain importer rejects OpenSSL 3 defaults.
openssl pkcs12 -export -out "$TMP/id.p12" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -name "$NAME" -passout pass:smoothscroll \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1

echo "Importing into login keychain..."
security import "$TMP/id.p12" -k "$KEYCHAIN" -P smoothscroll \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "Trusting certificate for code signing (macOS may ask for your password)..."
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

echo ""
security find-identity -v -p codesigning | grep "$NAME" || {
    echo "Identity not visible yet; try again after approving the trust dialog."; exit 1; }
echo "Done. build.sh will now sign with '$NAME'."
