#!/usr/bin/env bash
# Renovate post-upgrade task (renovate.json; allowed by RENOVATE_ALLOWED_COMMANDS
# in .github/workflows/renovate.yml). Also fine to run by hand.
#
# services.caddy.package (modules/web/sites.nix) is pkgs.caddy.withPlugins,
# whose source, Caddy plus its plugins' Go modules, is a fixed-output
# derivation pinned by `hash`. A nixpkgs bump that moves Caddy changes that
# hash, and Renovate's nix manager only rewrites flake.lock. So after a lock
# update this builds just that source (a module download, no compile) and, on
# a hash mismatch, writes the hash Nix got into sites.nix. Any other failure
# exits non-zero, which Renovate reports on the PR.
set -euo pipefail
cd "$(dirname "$0")/.."

file=modules/web/sites.nix
attr=".#nixosConfigurations.jenkosrv-fsn1-3.config.services.caddy.package.src"
nix=(nix --extra-experimental-features "nix-command flakes")

if log=$("${nix[@]}" build --no-link "$attr" 2>&1); then
  echo "update-caddy-hash: $file is up to date"
  exit 0
fi

got=$(sed -nE 's/^[[:space:]]*got:[[:space:]]*(sha256-[A-Za-z0-9+/=]+).*/\1/p' <<<"$log" | tail -n 1)
if [ -z "$got" ]; then
  printf '%s\n' "$log" >&2
  echo "update-caddy-hash: build failed, and not on a hash mismatch" >&2
  exit 1
fi

pattern='^([[:space:]]*hash = ")sha256-[A-Za-z0-9+/=]+(";)$'
if [ "$(grep -cE "$pattern" "$file")" != 1 ]; then
  echo "update-caddy-hash: expected exactly one 'hash = \"sha256-...\";' line in $file" >&2
  exit 1
fi
sed -i -E "s|$pattern|\1$got\2|" "$file"
echo "update-caddy-hash: $file now has $got"

# The new hash must now build.
"${nix[@]}" build --no-link "$attr"
