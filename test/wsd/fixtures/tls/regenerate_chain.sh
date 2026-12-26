#!/bin/sh
# Regenerates the synthetic chain fixture: chain_leaf.pem (leaf, then intermediate CA),
# chain_leaf.key and chain_leaf_only.pem (the leaf alone, for its digest). The root CA is
# not part of the fixture and its key stays in a temporary directory. The certificates are
# valid for 100 years and no platform trusts them, so the date limit of macOS does not apply.
set -eu
out=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
cd "$tmp"
cat > ca.cnf <<'CNF'
basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
CNF
cat > leaf.cnf <<'CNF'
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=IP:127.0.0.1,DNS:localhost
authorityKeyIdentifier=keyid
CNF
openssl genrsa -out root.key 2048 2>/dev/null
openssl req -x509 -new -key root.key -sha256 -days 36500 -subj "/O=Synthetic Test/CN=Synthetic Chain Root" \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" -out root.pem
openssl genrsa -out inter.key 2048 2>/dev/null
openssl req -new -key inter.key -subj "/O=Synthetic Test/CN=Synthetic Chain Intermediate" -out inter.csr
openssl x509 -req -in inter.csr -CA root.pem -CAkey root.key -CAcreateserial -days 36500 -sha256 \
  -extfile ca.cnf -out inter.pem 2>/dev/null
openssl genrsa -out chain_leaf.key 2048 2>/dev/null
openssl req -new -key chain_leaf.key -subj "/O=Synthetic Test/CN=Synthetic Chain Leaf" -out leaf.csr
openssl x509 -req -in leaf.csr -CA inter.pem -CAkey inter.key -CAcreateserial -days 36500 -sha256 \
  -extfile leaf.cnf -out chain_leaf_only.pem 2>/dev/null
cat chain_leaf_only.pem inter.pem > chain_leaf.pem
cp chain_leaf.pem chain_leaf_only.pem chain_leaf.key "$out/"
