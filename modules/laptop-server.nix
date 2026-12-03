# Make the laptop behave like a server: no sleep, lid ignored, screens off,
# NVIDIA chip off, battery kept at 80% and used as a small UPS.
{ pkgs, ... }:
{
  # Lid does nothing, in every situation.
  services.logind.settings.Login = {
    HandleLidSwitch = "ignore";
    HandleLidSwitchExternalPower = "ignore";
    HandleLidSwitchDocked = "ignore";
  };

  # No sleep of any kind.
  systemd.targets = {
    sleep.enable = false;
    suspend.enable = false;
    hibernate.enable = false;
    hybrid-sleep.enable = false;
  };

  # Text console blanks after a minute (HDMI still works for repairs).
  boot.kernelParams = [ "consoleblank=60" ];

  # Both backlights off: the main panel and the ScreenPad in the touchpad.
  systemd.services.backlights-off = {
    description = "Turn off the laptop's built-in screens";
    after = [ "systemd-udev-settle.service" "multi-user.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig.Type = "oneshot";
    script = ''
      for b in intel_backlight asus_screenpad; do
        d=/sys/class/backlight/$b
        [ -d "$d" ] || continue
        echo 0 > "$d/brightness" || true
        [ -e "$d/bl_power" ] && echo 4 > "$d/bl_power" || true
      done
    '';
  };

  # NVIDIA MX250: no driver, and the device is removed from the PCI bus at boot.
  boot.blacklistedKernelModules = [ "nouveau" "nvidia" "nvidia_drm" "nvidia_modeset" ];
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", ATTR{remove}="1"
  '';

  # Battery charge cap. ASUS can reset it to 100 on reboot, so set it at every boot.
  systemd.services.battery-charge-cap = {
    description = "Cap battery charge at 80%";
    wantedBy = [ "multi-user.target" ];
    serviceConfig.Type = "oneshot";
    script = ''
      f=/sys/class/power_supply/BAT0/charge_control_end_threshold
      [ -e "$f" ] && echo 80 > "$f"
    '';
  };

  # Battery as a UPS: clean shutdown at 10%.
  services.upower = {
    enable = true;
    usePercentageForPolicy = true;
    percentageLow = 20;
    percentageCritical = 12;
    percentageAction = 10;
    criticalPowerAction = "PowerOff";
  };

  services.thermald.enable = true;
}
