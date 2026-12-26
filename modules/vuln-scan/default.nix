# Weekly vulnerability scan of the running system, mailed when anything is
# open, newly resolved, or the scan itself failed (see vuln-scan.py); failed
# auto-upgrades are mailed too. Findings
# go to email, never to this repo: it is public, and an open-findings list for
# a live server doesn't belong in it.
#
# The scan reads /run/current-system, so it reports what is actually deployed.
# vulnix needs the system's .drv files, which exist here once an auto-upgrade
# has evaluated the flake on the server (a `make deploy` copies outputs only);
# until then the report says vulnix couldn't run and govulncheck still does.
# A small server can leave vulnix to vps-config's weekly workflow, which runs
# the same script over a build of `main` (`scanners`).
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.security.vulnScan;

  settings = pkgs.writeText "vuln-scan.json" (
    builtins.toJSON {
      inherit (cfg)
        mailTo
        mailFrom
        minScore
        goIgnore
        scanners
        ;
      whitelist = "${cfg.whitelist}";
      system = "/run/current-system";
      stateDir = "/var/lib/vuln-scan";
      cacheDir = "/var/cache/vuln-scan";
      # A run that hasn't finished in an hour is crawling at MemoryHigh.
      vulnixTimeoutSec = 3600;
    }
  );

  # Mails the tail of a failed unit's journal; the unit is the argument
  # (mail-unit-failure@<unit>.service, used through onFailure).
  failureMail = pkgs.writeShellScript "mail-unit-failure" ''
    {
      printf 'From: %s\nTo: %s\nSubject: [%s] %s failed\n\n' \
        ${lib.escapeShellArg cfg.mailFrom} ${lib.escapeShellArg cfg.mailTo} ${config.networking.hostName} "$1"
      ${config.systemd.package}/bin/journalctl --unit "$1" --lines 60 --no-pager
    } | ${pkgs.msmtp}/bin/msmtp --read-recipients
  '';
in
{
  options.security.vulnScan = {
    enable = lib.mkEnableOption "the weekly mailed vulnerability scan";

    mailTo = lib.mkOption {
      type = lib.types.str;
      description = "Where reports go.";
    };

    mailFrom = lib.mkOption {
      type = lib.types.str;
      default = cfg.mailTo;
      defaultText = lib.literalExpression "config.security.vulnScan.mailTo";
      description = "Sender address; must be one the SMTP account may send as.";
    };

    smtp = {
      host = lib.mkOption {
        type = lib.types.str;
        default = "smtp.fastmail.com";
        description = "SMTP submission server (STARTTLS on port 587).";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = cfg.mailFrom;
        defaultText = lib.literalExpression "config.security.vulnScan.mailFrom";
        description = "SMTP login.";
      };
      passwordFile = lib.mkOption {
        type = lib.types.str;
        description = "File holding the SMTP password (a Fastmail app password), readable by root.";
      };
    };

    dates = lib.mkOption {
      type = lib.types.str;
      # After the nightly auto-upgrade (04:40), so the scan sees its result.
      default = "Mon *-*-* 06:17";
      description = "When to scan (systemd calendar event).";
    };

    minScore = lib.mkOption {
      type = lib.types.float;
      default = 7.0;
      description = "Lowest CVSS v3 base score reported from vulnix. Not-yet-scored CVEs are always reported.";
    };

    scanners = lib.mkOption {
      type = lib.types.nonEmptyListOf (
        lib.types.enum [
          "vulnix"
          "govulncheck"
        ]
      );
      default = [
        "vulnix"
        "govulncheck"
      ];
      description = ''
        Which scanners to run here. vulnix has peaked at 2.8 GB of memory
        rebuilding its NVD cache; govulncheck stays well under 1 GB.
      '';
    };

    whitelist = lib.mkOption {
      type = lib.types.path;
      default = ./vulnix-whitelist.toml;
      description = "vulnix whitelist of triaged false positives.";
    };

    goIgnore = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "GO-2026-5932" = "x/crypto/openpgp is linked but never called with untrusted input";
      };
      description = "Go vulnerability IDs to leave out of reports, each with the reason.";
    };
  };

  config = lib.mkIf cfg.enable {
    programs.msmtp = {
      enable = true;
      accounts.default = {
        inherit (cfg.smtp) host user;
        from = cfg.mailFrom;
        # 587 with STARTTLS, not implicit TLS on 465: Hetzner Cloud blocks
        # outbound 25 and 465 by default, and the connection just hangs.
        port = 587;
        tls = true;
        tls_starttls = true;
        # Give up on an unreachable server instead of hanging the unit.
        timeout = 30;
        auth = true;
        passwordeval = "${pkgs.coreutils}/bin/cat ${cfg.smtp.passwordFile}";
      };
    };

    systemd.services.vuln-scan = {
      description = "Scan the running system for known vulnerabilities";
      after = [
        "network-online.target"
        "nixos-upgrade.service"
      ];
      wants = [ "network-online.target" ];
      onFailure = [ "mail-unit-failure@vuln-scan.service" ];
      path = map (scanner: pkgs.${scanner}) cfg.scanners ++ [
        pkgs.msmtp
        config.nix.package
      ];
      environment = {
        # Talk to the daemon instead of opening the store database directly,
        # which ProtectSystem leaves read-only.
        NIX_REMOTE = "daemon";
        HOME = "/var/cache/vuln-scan";
      };
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${pkgs.python3.interpreter} -I ${./vuln-scan.py} ${settings}";
        StateDirectory = "vuln-scan";
        CacheDirectory = "vuln-scan";
        # Root, because the Nix daemon only admits root and @wheel
        # (modules/nix.nix) and the SMTP password is root-only; the rest is
        # read-only.
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        CPUSchedulingPolicy = "idle";
        IOSchedulingClass = "idle";
        # vulnix's NVD cache rebuild has peaked at 2.8 GB (page cache included)
        # on a 3.7 GB server, enough to have the kernel OOM-kill Caddy. Above
        # MemoryHigh the scan is throttled and its memory reclaimed (page cache
        # first, then swapped to zram, modules/server.nix), so a rebuild is
        # slower and may not finish; MemoryMax is the hard stop. zram's
        # compressed pages are not charged to this cgroup, so MemorySwapMax
        # caps what the scan may push into zram (at ~3:1 that is under 200 MB
        # of RAM), keeping about 1 GB for everything else. Hitting MemoryMax
        # kills vulnix inside this unit only. OOMPolicy=continue keeps the unit
        # (and so the script) running after that kill, as systemd's default
        # stops the whole unit: the report then goes out with govulncheck's
        # findings and a note that vulnix couldn't run, rather than a failure
        # mail. The script also stops vulnix after an hour (vulnixTimeoutSec),
        # since a rebuild throttled at MemoryHigh crawled for five hours before
        # reaching MemoryMax. vulnix commits its cache only at the end of a
        # rebuild, and rebuilds whenever the last one is 7 days old, so after a
        # rebuild is stopped each weekly run starts it again: these limits
        # protect the server, they don't get vulnix's results back. The
        # positive OOM score makes the scan the first choice if the whole
        # machine runs out anyway.
        MemoryHigh = "1536M";
        MemoryMax = "2560M";
        MemorySwapMax = "512M";
        OOMScoreAdjust = 500;
        OOMPolicy = "continue";
      };
    };

    systemd.services."mail-unit-failure@" = {
      description = "Mail that %i failed";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${failureMail} %i";
      };
    };

    # A failed auto-upgrade leaves the server on its old generation without a
    # word (e.g. a flake bump that no longer builds). Mail those too.
    systemd.services.nixos-upgrade.onFailure = lib.mkIf config.system.autoUpgrade.enable [
      "mail-unit-failure@nixos-upgrade.service"
    ];

    systemd.timers.vuln-scan = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = cfg.dates;
        Persistent = true;
        RandomizedDelaySec = "15min";
      };
    };
  };
}
