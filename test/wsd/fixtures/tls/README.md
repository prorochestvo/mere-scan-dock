# Synthetic TLS fixtures

These certificates and keys are synthetic test data for the local TLS fake. They hold no real
names, hosts, or devices, and they secure nothing. Each names only `127.0.0.1` and
`localhost`.

- `ca.pem`: a test certificate authority (CA) that stands in for platform trust. Its key was
  discarded after signing.
- `trusted.pem`, `trusted.key`: a leaf certificate signed by that CA. It is valid for 397 days,
  because macOS rejects a longer validity even under a custom anchor. Run
  `regenerate_trusted.sh` when it expires.
- `selfsigned_a.*`, `selfsigned_b.*`: two self-signed leaf certificates with different keys, valid for 100 years.
- `chain_leaf.pem`, `chain_leaf.key`, `chain_leaf_only.pem`: a leaf signed by an intermediate CA
  that a synthetic root signed. `chain_leaf.pem` holds the leaf, then the intermediate, as a
  scanner sends it; the root is not included. `chain_leaf_only.pem` holds the leaf alone, to
  compute its digest. Run `regenerate_chain.sh` to create them again.
