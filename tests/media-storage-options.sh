# Checks that modules/media-storage.nix is set up on the laptop as the spec says. Run: scripts/nix.sh sh tests/media-storage-options.sh
c=.#nixosConfigurations.indehome.config
r=0
chk() { v=$(nix eval --json "$c.$1" 2>/dev/null || echo MISSING); if [ "$v" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1 = $v (want $2)"; r=1; fi; }
nix eval --raw "$c.systemd.units.\"srv-media.mount\".text" 2>/dev/null | grep -qx 'What=/srv/media.img' && echo "ok   /srv/media mounts /srv/media.img" || { echo "FAIL /srv/media mounts /srv/media.img"; r=1; }
chk indehome.media.imageSize '"256G"'
chk users.groups.media.gid 2000
nix eval --raw "$c.systemd.units.\"srv-music.mount\".text" 2>/dev/null | grep -qx 'What=/srv/music.img' && echo "ok   /srv/music mounts /srv/music.img" || { echo "FAIL /srv/music mounts /srv/music.img"; r=1; }
chk indehome.music.imageSize '"100G"'
chk systemd.services.media-image.restartIfChanged false
chk systemd.services.music-image.restartIfChanged false
for n in media music; do
  nix eval --json "$c.systemd.services.$n-image.unitConfig.RequiresMountsFor" 2>/dev/null | grep -q '"/srv"' && echo "ok   $n-image needs /srv" || { echo "FAIL $n-image needs /srv"; r=1; }
done
chk services.restic.backups.drive.paths '["/home","/var/lib"]'
exit $r
