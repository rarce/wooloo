#!/bin/sh
# Create wooloo's release code-signing certificate: a self-signed certificate for code signing,
# valid for 20 years. Run it once; renewing or replacing it changes the app's code identity, and
# macOS then asks every user again for folder, Keychain and notification access.
#
#   scripts/create-signing-certificate.sh <output directory>
#
# Writes into the output directory, which must not exist yet:
#   wooloo-signing.p12        the private key and certificate (keep it secret, outside the repo)
#   wooloo-signing.password   the .p12 password
#   wooloo-signing.pem        the certificate alone; commit it as scripts/release-signing-certificate.pem
#
# Then store the secrets the release workflow reads:
#   base64 -i <dir>/wooloo-signing.p12 | gh secret set WOOLOO_SIGNING_P12
#   gh secret set WOOLOO_SIGNING_PASSWORD < <dir>/wooloo-signing.password
set -eu

if [ $# -ne 1 ]; then
    echo "usage: $0 <output directory>" >&2
    exit 2
fi
task_output=$1
if [ -e "$task_output" ]; then
    echo "error: $task_output already exists; nothing was replaced" >&2
    exit 1
fi
# macOS's LibreSSL writes a .p12 that `security import` reads (OpenSSL 3 defaults to AES-based
# PKCS#12, which older macOS versions reject).
task_openssl=/usr/bin/openssl

umask 077
mkdir -p "$task_output"
task_config="$task_output/openssl.cnf"
cat > "$task_config" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = wooloo release signing
O = wooloo
[ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

"$task_openssl" req -x509 -newkey rsa:3072 -nodes -sha256 -days 7300 \
    -config "$task_config" -keyout "$task_output/key.pem" -out "$task_output/wooloo-signing.pem" 2>/dev/null
"$task_openssl" rand -base64 32 | tr -d '\n' > "$task_output/wooloo-signing.password"
"$task_openssl" pkcs12 -export -name "wooloo release signing" \
    -inkey "$task_output/key.pem" -in "$task_output/wooloo-signing.pem" \
    -out "$task_output/wooloo-signing.p12" -passout "file:$task_output/wooloo-signing.password"
rm -f "$task_output/key.pem" "$task_config"

task_sha1=$("$task_openssl" x509 -in "$task_output/wooloo-signing.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')
echo "Wrote $task_output (certificate SHA-1 $task_sha1)"
echo "Next: copy $task_output/wooloo-signing.pem to scripts/release-signing-certificate.pem and set the"
echo "WOOLOO_SIGNING_P12 and WOOLOO_SIGNING_PASSWORD secrets (see the top of this script)."
