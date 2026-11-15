# Battery protection: warn, then hibernate before the battery runs flat,
# whether the laptop is awake or suspended. A fully drained battery leaves the
# firmware refusing to boot until it has charged for a while, even on mains.
# Hibernation resumes from the encrypted swap (boot.resumeDevice is set in the
# host file).
#
# Inside a Plasma session PowerDevil owns the lid/sleep button and shows the
# low/critical battery notifications, using its own thresholds from the user's
# powerdevilrc (not the UPower ones below). Set System Settings -> Power
# Management -> On Battery -> "When sleeping, enter: Standby, then hibernate"
# once per user so a suspended laptop also hibernates before going flat. That
# lives in the user's powerdevilrc and is deliberately not managed here (a Home
# Manager file would be read-only and break the GUI).
{
  # System-level critical-battery policy, independent of the desktop session
  # (Plasma already enables UPower). The NixOS defaults are 20/5/2 with
  # HybridSleep, which waits until 2% then sits suspended and drains to 0.
  # Only percentageAction has a real effect: UPower itself runs
  # criticalPowerAction there, whatever session is active.
  services.upower = {
    enable = true;
    # Only sets UPower's WarningLevel for clients that read it. Plasma shows no
    # warning from this; PowerDevil uses its own levels from powerdevilrc.
    percentageLow = 15;
    # As above: WarningLevel only, no notification from UPower.
    percentageCritical = 10;
    # UPower takes criticalPowerAction at this level. This is the one that
    # matters.
    percentageAction = 5;
    # Hibernate keeps the session and draws no power. UPower falls back to
    # power-off if hibernation isn't available.
    criticalPowerAction = "Hibernate";
  };

  # suspend-then-hibernate: while suspended, wake periodically to measure the
  # battery and hibernate before it gets critically low, or after
  # HibernateDelaySec at the latest.
  systemd.sleep.settings.Sleep = {
    HibernateDelaySec = "3h";
    SuspendEstimationSec = "30min";
  };

  # Lid handling when logind is in charge (e.g. at the SDDM greeter, before
  # anyone logs in). In a Plasma session PowerDevil takes over the lid.
  services.logind.settings.Login = {
    HandleLidSwitch = "suspend-then-hibernate";
    HandleLidSwitchExternalPower = "suspend";
  };
}
