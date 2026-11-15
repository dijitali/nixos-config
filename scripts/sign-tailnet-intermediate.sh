#!/usr/bin/env bash
# Issue the intermediate CA that Caddy signs tailnet-only sites' certificates
# with (modules/web/tailnet.nix). The root CA's private key is read from
# 1Password with the CLI (`op`), held only in memory and handed to openssl
# over a pipe, so it never touches disk here; only the root's certificate and
# this intermediate ever reach the server.
#
#   ROOT_KEY_REF=op://VAULT/ITEM/FIELD scripts/sign-tailnet-intermediate.sh ROOT_CRT OUT_DIR [ZONE] [DAYS]
#
# ROOT_KEY_REF is the 1Password secret reference for the root key; it has no
# default, so the vault layout stays out of this public repo. ROOT_KEY_FILE
# reads the key from a file instead, skipping 1Password (the VM test uses it
# with a throwaway root).
#
# Writes OUT_DIR/{root.crt,intermediate.crt,intermediate.key}, only once the
# intermediate verifies against ROOT_CRT. The intermediate is limited so that
# a leaked key is worth little:
#   - name-constrained to ZONE (default int.ieuan.net) and its subdomains,
#     with no IP-address certificates;
#   - serverAuth only (an EKU on a CA constrains everything below it), so it
#     can't mint client certificates that pass mTLS checks against the root;
#   - pathlen:0, so it can't create further CAs.
# DAYS defaults to 730. Install the three files on the server as described
# in README.md (Tailnet services), then restart Caddy.
set -euo pipefail

if [ $# -lt 2 ]; then
  sed -n '8p' "$0" >&2
  exit 64
fi

root_crt=$1 out=$2 zone=${3:-int.ieuan.net} days=${4:-730}

# In a variable rather than a pipe straight into openssl, so a failed or
# cancelled `op read` stops the script instead of signing with nothing.
if [ -n "${ROOT_KEY_FILE:-}" ]; then
  root_key=$(<"$ROOT_KEY_FILE")
else
  [ -n "${ROOT_KEY_REF:-}" ] || {
    echo "set ROOT_KEY_REF to the root key's 1Password secret reference (op://VAULT/ITEM/FIELD)" >&2
    exit 64
  }
  command -v op > /dev/null || {
    echo "1Password CLI (op) not found; install it or set ROOT_KEY_FILE" >&2
    exit 69
  }
  root_key=$(op read "$ROOT_KEY_REF")
fi
[ -n "$root_key" ] || {
  echo "root key is empty" >&2
  exit 65
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/ext.cnf" <<EOF
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
extendedKeyUsage = serverAuth
nameConstraints = critical, permitted;DNS:${zone}, excluded;IP:0.0.0.0/0.0.0.0, excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF

(
  umask 077
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$tmp/intermediate.key"
)
openssl req -new -key "$tmp/intermediate.key" -subj "/CN=${zone} Intermediate CA" -out "$tmp/req.csr"
printf '%s\n' "$root_key" | openssl x509 -req -in "$tmp/req.csr" -CA "$root_crt" -CAkey /dev/stdin \
  -set_serial "0x$(openssl rand -hex 16)" -days "$days" -sha256 \
  -extfile "$tmp/ext.cnf" -out "$tmp/intermediate.crt"
unset root_key

# Also catches a key that doesn't belong to ROOT_CRT: openssl signs with
# whatever key it is given.
openssl verify -CAfile "$root_crt" "$tmp/intermediate.crt"

mkdir -p "$out"
cp "$root_crt" "$out/root.crt"
cp "$tmp/intermediate.crt" "$out/intermediate.crt"
(
  umask 077
  cp "$tmp/intermediate.key" "$out/intermediate.key"
)
openssl x509 -in "$out/intermediate.crt" -noout -subject -enddate
