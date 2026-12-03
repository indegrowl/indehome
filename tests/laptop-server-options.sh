# Checks that modules/laptop-server.nix sets the server behaviour. Run: scripts/nix.sh sh tests/laptop-server-options.sh
set -e
c=.#nixosConfigurations.indehome.config
e() { nix eval --json "$c.$1" 2>/dev/null || echo MISSING; }
r=0
chk() { v=$(e "$1"); if [ "$v" = "$2" ]; then echo "ok   $1 = $v"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
chk services.logind.settings.Login.HandleLidSwitch '"ignore"'
chk services.logind.settings.Login.HandleLidSwitchExternalPower '"ignore"'
chk services.logind.settings.Login.HandleLidSwitchDocked '"ignore"'
chk systemd.targets.suspend.enable false
chk systemd.targets.hibernate.enable false
chk systemd.targets.sleep.enable false
chk systemd.targets.hybrid-sleep.enable false
chk services.upower.criticalPowerAction '"PowerOff"'
chk services.upower.percentageAction 10
chk services.thermald.enable true
e boot.kernelParams | grep -q '"consoleblank=60"' && echo "ok   consoleblank=60" || { echo "FAIL consoleblank"; r=1; }
nix eval --json $c.systemd.services.battery-charge-cap.script | grep -q 'echo 80' && echo "ok   charge cap 80" || { echo "FAIL charge cap"; r=1; }
nix eval --json $c.services.udev.extraRules | grep -q '0x10de' && echo "ok   nvidia udev rule" || { echo "FAIL nvidia rule"; r=1; }
exit $r
