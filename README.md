# NixOS Configuration

Flake-based NixOS + Home Manager configuration.

## Repository Structure

```
.
├── flake.nix                 # Inputs (nixpkgs, home-manager, nixos-hardware, disko, impermanence) + outputs
├── flake.lock                # Pinned input versions (generated)
├── lib/
│   └── mkSystem.nix          # Helper that builds a host from a name + user (+ headless)
├── hosts/
│   ├── jenkonix-2/
│   │   ├── default.nix       # Host wiring: hostname, LUKS, imports, stateVersion
│   │   └── hardware-configuration.nix  # Machine-generated (see below)
│   ├── jenkosrv-fsn1-3/      # Hetzner Cloud web server (headless)
│   │   ├── default.nix       # Host wiring: GRUB, addresses, Tailscale tags
│   │   └── disk-config.nix   # disko layout: /boot + /nix on disk, tmpfs /
│   └── droid/                # Android/Termux (Nix-on-Droid)
│       ├── default.nix       # environment.packages, shell, flakes
│       └── home.nix          # Lighter Home Manager config for mobile
├── modules/                  # Reusable system modules
│   ├── boot.nix              # Boot loader + kernel hardening
│   ├── networking.nix        # NetworkManager, firewall, Tailscale, Avahi
│   ├── desktop.nix           # Plasma 6, SDDM, PipeWire, printing
│   ├── hardware.nix          # Bluetooth, scanners, firmware (fwupd)
│   ├── security.nix          # sudo, AppArmor, smartcards, SSH/GnuPG agents
│   ├── secure-boot.nix       # UEFI Secure Boot via lanzaboote (docs/secure-boot.md)
│   ├── server.nix            # Headless baseline: SSH, networkd, firewall, Tailscale, sudo
│   ├── impermanence.nix      # Wipe-on-boot root; state on a /persist Hetzner volume
│   ├── web/sites.nix         # Caddy + site configs from the site repos (flake inputs)
│   ├── web/tailnet.nix       # Tailnet-only sites: split DNS + family-CA certs
│   ├── observability/        # Loki + Alloy + Grafana for Caddy's logs
│   ├── locale.nix            # Time zone + locale
│   ├── packages.nix          # System programs + environment.systemPackages
│   └── nix.nix               # Nix daemon, GC, flake auto-upgrade
├── users/
│   └── ieuan/
│       ├── nixos.nix         # System account (desktop)
│       ├── server.nix        # System account (headless: SSH keys, wheel)
│       └── home.nix          # Home Manager configuration
├── tests/
│   └── jenkosrv-fsn1-3.nix   # NixOS VM test of the web server (see Testing)
└── Makefile                  # switch / test / boot / deploy / test-server / update / check / fmt
```

Adding a new machine is a single `mkSystem` entry in `flake.nix` plus a
directory under `hosts/`. Home Manager is wired in as a NixOS module by
`lib/mkSystem.nix`, so `home.nix` changes apply during a normal system rebuild.
Pass `headless = true` for servers: Home Manager is skipped and the user is
defined by `users/<user>/server.nix` instead of `nixos.nix`.

## First-time setup / `hardware-configuration.nix`

The per-machine hardware scan is **not** committed by default. Flakes only see
files tracked by git, so after cloning on a machine you must generate it and
add it:

```sh
sudo nixos-generate-config --show-hardware-config \
  > hosts/jenkonix-2/hardware-configuration.nix
git add hosts/jenkonix-2/hardware-configuration.nix
```

## Applying Changes

You no longer need to copy files into `/etc/nixos`; build directly from this
checkout with `--flake`.

```sh
make switch    # build + activate + set as default boot entry
make test      # activate without making it default (reverts on reboot)
make boot      # set as default boot entry without activating now
```

These wrap `sudo nixos-rebuild <action> --flake ".#jenkonix-2"`. Target another
host with `make switch NIXNAME=<host>`.

### Validate before applying

```sh
make check     # nix flake check
```

`nix flake check` evaluates every configuration and also runs the VM tests
under `checks` (see [Testing](#testing)), so it needs KVM and takes a minute or
two. `make test` above is unrelated: it is `nixos-rebuild test` on this
machine.

## Updating

```sh
make update    # nix flake update  -> bumps flake.lock, commit the result
make update-sites  # bump only the web server's site repos (web.sites)
make switch
```

Auto-upgrade is enabled (`modules/nix.nix`) and rebuilds from the flake on
GitHub. Because inputs are pinned by `flake.lock`, upgrades only move when you
run `make update` and push the new lock file.

Renovate (`renovate.json`, run by `.github/workflows/renovate.yml`) opens
those bumps as one weekly lock maintenance PR: `nix flake update` of every
input, the site repos included, so whatever a site has merged (its own
Renovate PRs, a Caddy change) ships with it. Merging a PR is the deploy, since
the nightly auto-upgrade builds `main`, and that PR merges itself: the
workflow's second job runs the server VM test (`make test-server`, with KVM)
and evaluates the laptop, then reports a `test-server` status that Renovate's
automerge waits for. A failed test leaves the PR open; re-test it with *Run
workflow* and "retest" ticked. Other Renovate PRs (a nixpkgs channel jump)
stay manual. Caddy is built with the caddy-ratelimit plugin, pinned by a
fixed-output hash that changes whenever nixpkgs moves Caddy; Renovate's
`postUpgradeTasks` runs `scripts/update-caddy-hash.sh` to rewrite it in the
same commit (`make update` runs it too). The workflow runs with its
`GITHUB_TOKEN` and reaches the private site repos through git `insteadOf`
rules that map the `github-<repo>` SSH aliases to HTTPS with the
`RENOVATE_SITES_TOKEN` secret (Contents: read on the six site repos); the
lock keeps the SSH URLs. It needs Settings > Actions > General > "Allow GitHub
Actions to create and approve pull requests". Its
nix manager can't bump one input at a time unless `flake.nix` pins a `rev`, so
tag-pinned inputs (disko, lanzaboote) still move only when you change the tag.
`make update-sites` remains for shipping a site change before the weekly PR.

If a broken change reaches `main` anyway, the server's auto-upgrade fails,
the server stays on its current generation, and the failure is mailed (see
Vulnerability reports).

## Servers

`jenkosrv-fsn1-3` is a Hetzner Cloud VM. Its first install is done by
nixos-anywhere from the OpenTofu in the
[vps-config](https://github.com/dijitali/vps-config) repo (see
`docs/nixos-migration.md` there), which partitions the disk with
`hosts/jenkosrv-fsn1-3/disk-config.nix` and installs this flake. No addresses
are pinned here: IPv4 comes from DHCP and IPv6 from Hetzner's metadata service
at boot (`server.hetznerMetadataIPv6`). Its root
filesystem is a tmpfs, so every boot starts from this flake; only
`/nix/persist` (install-time secrets) and the separate `/persist` volume
(listed in `modules/impermanence.nix` and the host file) survive. After that:

```sh
make test-server   # check the change in VMs first (see Testing)
make deploy    # build here, activate over SSH (nixos-rebuild --target-host)
```

`make deploy` ships this checkout as it is, branch and uncommitted changes
included; the next nightly auto-upgrade returns the server to `main`.

`modules/server.nix` enables passwordless sudo for `wheel` so this, and the
`sudo systemctl reload caddy` in ieuan-net's deploy script, run without a
prompt. The server also auto-upgrades from this flake on GitHub
(`modules/nix.nix`), so pushing a new `flake.lock` updates it too.

### Logs (Loki, Alloy, Grafana)

Caddy logs every request to every site as JSON to `/var/log/caddy/access.log`.
`modules/web/sites.nix` turns this on centrally by patching the adapted
config, so sites' own `log` blocks are overridden. Alloy ships that file
(job `caddy-access`) and Caddy's journal (job `caddy`) to a single-binary
Loki on the server, kept for 90 days on `/persist`. Request host, method and
status are structured metadata, so a query looks like
`{job="caddy-access"} | host="www.ieuan.net" | status=~"5.."`.

Loki, Alloy and Grafana listen on localhost only. Grafana, with Loki
provisioned as its datasource, is at <https://o11y.int.ieuan.net/>, a tailnet
service (below). Log in as `admin`/`admin` the first time and change the
password straight away.

### Tailnet services (`*.int.ieuan.net`)

`modules/web/tailnet.nix` serves sites that exist only on the tailnet
(`web.tailnet.sites`, e.g. `o11y` for Grafana), with nothing public:

- **DNS.** CoreDNS answers for `int.ieuan.net` on `tailscale0` only, with the
  server's tailnet addresses. vps-config's Tailscale config routes that zone
  to it (split DNS), so only tailnet devices resolve these names; the public
  `ieuan.net` zone has no `int` records.
- **TLS.** Caddy issues the certificates from an intermediate of the Jenkins
  Family root CA, which our devices already trust. Private CAs don't log to
  Certificate Transparency, so the names never become public. The
  intermediate is limited to `int.ieuan.net`, server certificates only, and
  can't create further CAs; the root key never touches the server.
- **Access.** Caddy drops any request to these sites that doesn't come from a
  tailnet address, and Tailscale's ACL decides which devices get that far.

The CA files live in `/nix/persist/secrets/tailnet-ca/`, outside this public
repo. If they're missing, the switch is refused (`system.preSwitchChecks`),
because Caddy couldn't load its config and every public site would go down.
That applies to `make deploy` and the nightly auto-upgrade alike. Issue the
intermediate and install it before the first deploy. The script reads the
root key from 1Password (`op read`) and keeps it in memory only; pass its
secret reference in `ROOT_KEY_REF`. The root certificate is in the jnkns-uk
repo:

```sh
ROOT_KEY_REF='op://VAULT/ITEM/FIELD' \
  scripts/sign-tailnet-intermediate.sh ../jnkns-uk/jenkins-family-root-ca-2026.crt out/   # valid 2 years
ssh jenkosrv-fsn1-3 'sudo install -d -m 0700 /nix/persist/secrets/tailnet-ca'
for f in root.crt intermediate.crt intermediate.key; do
  ssh jenkosrv-fsn1-3 "sudo install -m 0400 -o root /dev/stdin /nix/persist/secrets/tailnet-ca/$f" < "out/$f"
done
```

To renew, repeat that and run `sudo systemctl restart caddy`. A reload isn't
enough, because systemd copies the files in only when Caddy starts.

### Vulnerability reports

Every Monday the server scans what it is actually running and emails
hi@ieuan.net (`modules/vuln-scan`): vulnix checks the runtime closure against
NVD, and govulncheck checks every Go binary against the Go vulnerability
database (it catches what NVD hasn't categorised yet, and dependency modules
compiled into a binary). Clean weeks send nothing; a failed scan sends its
log. Reports never go into this repo, which is public.

Triage false positives into `modules/vuln-scan/vulnix-whitelist.toml` (per
package and CVE, with the reason) or `security.vulnScan.goIgnore` in the host
file. To run a scan now: `sudo systemctl start vuln-scan` on the server.

The scan mails through Fastmail with an app password in
`/nix/persist/secrets/smtp-password` (root, 0400), written at install time
by vps-config. vulnix needs the system's `.drv` files, which exist once an
auto-upgrade has evaluated the flake on the server; right after a
`make deploy` the report says vulnix couldn't run.

## Testing

The server has a NixOS VM test, `tests/jenkosrv-fsn1-3.nix`, exposed as
`checks.x86_64-linux.jenkosrv-fsn1-3`. It boots the real `jenkosrv-fsn1-3`
config in a QEMU VM next to a client VM. The test itself checks only the
server:

- it boots with no failed units, and `/persist` is mounted
- the firewall lets the client reach only SSH, HTTP and HTTPS
- Caddy has a certificate for every site host in its running config, and each
  answers over HTTP
- the access log reaches Loki through Alloy, and Grafana's Loki datasource
  can query it
- the tailnet-only site resolves through CoreDNS on (a stand-in) `tailscale0`
  and verifies against the root CA. A non-tailnet client is dropped. A
  throwaway CA, issued by the same script, stands in for the family one.
- after a reboot of the tmpfs root, certificates and machine-id survive on
  `/persist`

How each site behaves is tested in that site's own repo, with its own VM test
(`nix flake check` there).

Run it before deploying a server change:

```sh
make test-server   # nix build .#checks.x86_64-linux.jenkosrv-fsn1-3 -L
```

It takes about a minute once the server's closure is built. On failure the
log ends with the failing subtest and assertion. Nix caches a passing result,
so it only re-runs when the config, a locked site or the test changes (force it with
`--rebuild`).

**Requirements.** KVM (`/dev/kvm`) on the machine running it, and SSH access
to the private site repos, since the sites are flake inputs fetched over the
`github-*` host aliases that Home Manager adds to `~/.ssh/config`. On a fresh
machine, `make switch` first.

**What differs from production.** The test switches off what only works on
Hetzner or the real internet: the metadata-service IPv6 unit, Tailscale,
auto-upgrade, GRUB and the catch-all DHCP network. Caddy issues certificates
from its internal CA (`web.localCerts`) instead of Let's Encrypt, so requests
in the test don't verify them.

### Debugging interactively

Build the test driver and drive the VMs from its Python prompt:

```sh
nix build .#checks.x86_64-linux.jenkosrv-fsn1-3.driverInteractive
./result/bin/nixos-test-driver
>>> start_all()
>>> server.succeed("systemctl status caddy")
>>> server.shell_interact()   # root shell on the server VM
>>> test_script()             # run the whole test script
```

If QEMU fails with a glibc version error, unset `LD_LIBRARY_PATH` in that
shell first.

## Android / Termux (Nix-on-Droid)

The flake also exposes `nixOnDroidConfigurations.default` for a phone running
[Nix-on-Droid](https://github.com/nix-community/nix-on-droid). On the device:

1. Install the Nix-on-Droid app (F-Droid) and open it once to bootstrap Nix.
2. From a clone of this repo (or directly from GitHub), activate it:

   ```sh
   nix-on-droid switch --flake .#default
   ```

   If activation fails with store-path errors under proot, retry with
   `--impure`.

The device config lives in `hosts/droid/` and is intentionally lighter than the
laptop: terminal tooling only, no desktop or YubiKey signing. The input tracks
`nix-on-droid`'s `prerelease-25.11` branch (no stable `release-25.11` exists
yet) and follows this flake's `nixpkgs`/`home-manager`.

## Rolling Back

Boot into a previous generation from the systemd-boot menu, or:

```sh
sudo nixos-rebuild switch --rollback           # roll back the running system
home-manager generations                       # list HM generations
```

## Maintenance

```sh
make fmt                                        # format all Nix files (nixfmt)
sudo nix-collect-garbage --delete-older-than 30d
sudo nix-store --optimise
nixos-version
```

> GC and store optimisation also run automatically (configured in
> `modules/nix.nix`).
