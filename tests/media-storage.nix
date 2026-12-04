# VM test: the two capped images, media and music. Small images stand in for the 256G and 100G
# ones; checks layout and group, hardlinks inside each image, that a full image refuses writes
# while / keeps its space, that a failed mount can't block boot or touch the other image, and that
# a reboot mounts the same images instead of new ones.
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "media-storage";
  node.specialArgs = { inherit inputs; };
  nodes.machine = { ... }: {
    imports = [ ../modules/media-storage.nix ];
    indehome.media.imageSize = "1G";
    indehome.music.imageSize = "512M";
    virtualisation.diskSize = 4096;
    users.users.home.isNormalUser = true;
    services.openssh.enable = true;
  };
  testScript = ''
    machine.wait_for_unit("media-layout.service")
    machine.wait_for_unit("music-layout.service")

    with subtest("media image is an ext4 loop mount"):
        machine.succeed("findmnt -no FSTYPE /srv/media | grep -qx ext4")
        machine.succeed("findmnt -no SOURCE /srv/media | grep -q '^/dev/loop'")
        machine.succeed("test ! -e /srv/media.img.new")

    with subtest("music image is its own ext4 loop mount"):
        machine.succeed("findmnt -no FSTYPE /srv/music | grep -qx ext4")
        machine.succeed("test \"$(findmnt -no SOURCE /srv/music)\" != \"$(findmnt -no SOURCE /srv/media)\"")
        machine.succeed("test ! -e /srv/music.img.new")

    with subtest("folders: root:media, 2775"):
        for d in ["/srv/media", "/srv/media/downloads", "/srv/media/movies", "/srv/media/tv",
                  "/srv/music", "/srv/music/library", "/srv/music/downloads"]:
            machine.succeed(f"test \"$(stat -c '%U:%G %a' {d})\" = 'root:media 2775'")
        machine.fail("test -e /srv/media/music")

    with subtest("hardlink from downloads into movies keeps the media group"):
        machine.succeed("su home -c 'echo x > /srv/media/downloads/f && ln /srv/media/downloads/f /srv/media/movies/f'")
        machine.succeed("test \"$(stat -c '%h %G' /srv/media/movies/f)\" = '2 media'")

    with subtest("music hardlink from downloads into library"):
        machine.succeed("su home -c 'echo x > /srv/music/downloads/a && ln /srv/music/downloads/a /srv/music/library/a'")
        machine.succeed("test \"$(stat -c '%h %G' /srv/music/library/a)\" = '2 media'")

    with subtest("a failed mount cannot block boot or leak onto the root filesystem"):
        machine.fail("systemctl show -p Requires --value local-fs.target | grep -q srv-media.mount")
        machine.fail("systemctl show -p Requires --value local-fs.target | grep -q srv-music.mount")
        machine.succeed("systemctl show -p Requires --value media-layout.service | grep -q srv-media.mount")
        machine.succeed("systemctl show -p Requires --value music-layout.service | grep -q srv-music.mount")

    with subtest("each layout requires only its own mount"):
        machine.fail("systemctl show -p Requires --value music-layout.service | grep -q srv-media.mount")
        machine.fail("systemctl show -p Requires --value media-layout.service | grep -q srv-music.mount")

    with subtest("fstrim timer is on"):
        machine.succeed("systemctl is-enabled fstrim.timer")

    with subtest("caps hold and root keeps its space"):
        machine.fail("dd if=/dev/zero of=/srv/media/downloads/fill bs=1M 2>&1")
        machine.fail("dd if=/dev/zero of=/srv/music/downloads/fill bs=1M 2>&1")
        machine.succeed("df --output=avail -B1M / | tail -1 | awk '$1 > 500 {ok=1} END {exit !ok}'")
        machine.succeed("rm /srv/media/downloads/fill /srv/music/downloads/fill")

    with subtest("reboot mounts the same images, not new ones"):
        machine.succeed("echo keep > /srv/media/tv/marker && echo keep > /srv/music/library/marker && sync")
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("media-layout.service")
        machine.wait_for_unit("music-layout.service")
        machine.succeed("grep -qx keep /srv/media/tv/marker")
        machine.succeed("grep -qx keep /srv/music/library/marker")

    with subtest("each image is checked with e2fsck before it is mounted"):
        machine.succeed("journalctl -b -u media-image.service | grep -q 'media: clean'")
        machine.succeed("journalctl -b -u music-image.service | grep -q 'music: clean'")

    with subtest("a broken music image: boot finishes, media still mounts, nothing written under /srv/music"):
        machine.succeed("systemctl stop srv-music.mount")
        machine.succeed("dd if=/dev/urandom of=/srv/music.img bs=1M count=8 conv=notrunc,fsync")
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("multi-user.target")
        machine.wait_for_unit("sshd.service")
        machine.wait_for_unit("media-layout.service")
        machine.succeed("grep -qx keep /srv/media/tv/marker")
        machine.fail("mountpoint -q /srv/music")
        machine.succeed("test -z \"$(ls -A /srv/music 2>/dev/null)\"")
        machine.succeed("test -e /srv/music.img")
  '';
}
