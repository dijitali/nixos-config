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
│   └── jenkosrv-fsn1-3/      # Hetzner Cloud web server (headless)
│       ├── default.nix       # Host wiring: GRUB, addresses, Tailscale tags
│       └── disk-config.nix   # disko layout: /boot + /nix on disk, tmpfs /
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
│   ├── locale.nix            # Time zone + locale
│   ├── packages.nix          # System programs + environment.systemPackages
│   └── nix.nix               # Nix daemon, GC, flake auto-upgrade
├── users/
│   └── ieuan/
│       ├── nixos.nix         # System account (desktop)
│       ├── server.nix        # System account (headless: SSH keys, wheel)
│       ├── common.nix        # Home Manager: shared by the laptop and the phone
│       ├── home.nix          # Home Manager: laptop
│       └── droid.nix         # Home Manager: phone (see Phone)
├── tests/
│   └── jenkosrv-fsn1-3.nix   # NixOS VM test of the web server (see Testing)
└── Makefile                  # switch / test / boot / deploy / test-server / droid / update / check / fmt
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
and evaluates the laptop and the phone, then reports a `test-server` status that Renovate's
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

Pull requests from branches of this repo run it on GitHub too
(`.github/workflows/test.yml`), after checking that the laptop and the phone
evaluate, so a change can be written on a machine that can't run the test.
It takes about ten minutes. Renovate's lock maintenance PR is tested by its own
workflow (see [Updating](#updating)). Renovate's other PRs (a nixpkgs channel
jump) aren't tested by either, as GitHub starts no workflows for them: close and
reopen the PR yourself to run the test. PRs from forks aren't tested, as they
can't fetch the private site repos. Nothing stops an untested or failing PR
from being merged unless `test-server` is a required check on `main`.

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

## Phone

`homeConfigurations.droid` is for the Debian VM in Android's Terminal app
(arm64, user `droid`). Debian runs the system and Home Manager runs on its own
on top, so there is no `hosts/` entry. It has the laptop's shell, git and SSH
settings (`users/ieuan/common.nix`) plus a few terminal tools, without the
desktop parts or commit signing, as the VM can't use the YubiKeys. `main` only
accepts signed commits, so squash-merge PRs with commits made on the phone:
GitHub signs the squashed commit.

First-time setup, in the Terminal app. Install Nix:

```sh
sh <(curl -L https://nixos.org/nix/install) --daemon
```

Then open a new tab and activate the config. Debian's own `.bashrc` and
`.profile` are kept with a `.backup` suffix:

```sh
HOME_MANAGER_BACKUP_EXT=backup nix \
  --extra-experimental-features 'nix-command flakes' run \
  github:dijitali/nixos-config#homeConfigurations.droid.activationPackage
```

It's about 270 MiB to download and 1.1 GiB on disk. New tabs then open in zsh.
To apply later changes:

```sh
home-manager switch --flake github:dijitali/nixos-config#droid --refresh
make droid     # or, from a checkout
```

Nothing collects old generations automatically; run
`nix-collect-garbage --delete-older-than 30d` when space gets short.

An Android update can make the Terminal app insist on reinstalling Debian. The
old disk is then at `/mnt/backup`; repeat the setup above and copy back what
you need, such as `~/.ssh`.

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
