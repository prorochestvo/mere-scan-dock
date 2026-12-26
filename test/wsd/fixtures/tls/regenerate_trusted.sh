#!/bin/sh
# Regenerates the synthetic CA and the CA-signed leaf (ca.pem, trusted.pem, trusted.key).
# macOS rejects a leaf that is valid for more than 398 days, even under a custom trust
# anchor, so this leaf expires after 397 days. Run this script when the test
# "the CA-signed fixture is still valid" fails. The CA key stays in a temporary directory.
set -eu
out=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
cd "$tmp"
cat > ca.cnf <<'EOF'
[req]
distinguished_name=dn
prompt=no
x509_extensions=v3
[dn]
O=Synthetic Test
CN=Synthetic Test CA
[v3]
basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
EOF
cat > ext.cnf <<'EOF'
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1,DNS:localhost
authorityKeyIdentifier=keyid
EOF
openssl genrsa -out ca.key 2048 2>/dev/null
openssl req -x509 -new -key ca.key -sha256 -days 36500 -config ca.cnf -out ca.pem
openssl genrsa -out trusted.key 2048 2>/dev/null
openssl req -new -key trusted.key -subj "/O=Synthetic Test/CN=Synthetic Leaf Trusted" -out trusted.csr
openssl x509 -req -in trusted.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 397 -sha256 \
  -extfile ext.cnf -out trusted.pem 2>/dev/null
cp ca.pem trusted.pem trusted.key "$out/"
