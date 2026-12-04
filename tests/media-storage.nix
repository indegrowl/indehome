# VM test: the capped media filesystem. A small image stands in for the 256G one; checks the
# layout and group, hardlinks, that a full image refuses writes while / keeps its space, that a
# failed mount can't block boot, and that a reboot mounts the same image instead of a new one.
{ pkgs, inputs }:
pkgs.testers.runNixOSTest {
  name = "media-storage";
  node.specialArgs = { inherit inputs; };
  nodes.machine = { ... }: {
    imports = [ ../modules/media-storage.nix ];
    indehome.media.imageSize = "1G";
    virtualisation.diskSize = 4096;
    users.users.home.isNormalUser = true;
  };
  testScript = ''
    machine.wait_for_unit("media-layout.service")

    with subtest("image is an ext4 loop mount"):
        machine.succeed("findmnt -no FSTYPE /srv/media | grep -qx ext4")
        machine.succeed("findmnt -no SOURCE /srv/media | grep -q '^/dev/loop'")
        machine.succeed("test ! -e /srv/media.img.new")

    with subtest("folders: root:media, 2775"):
        for d in ["", "/downloads", "/movies", "/tv", "/music"]:
            machine.succeed(f"test \"$(stat -c '%U:%G %a' /srv/media{d})\" = 'root:media 2775'")

    with subtest("hardlink from downloads into movies keeps the media group"):
        machine.succeed("su home -c 'echo x > /srv/media/downloads/f && ln /srv/media/downloads/f /srv/media/movies/f'")
        machine.succeed("test \"$(stat -c '%h %G' /srv/media/movies/f)\" = '2 media'")

    with subtest("a failed mount cannot block boot or leak onto the root filesystem"):
        machine.fail("systemctl show -p Requires --value local-fs.target | grep -q srv-media.mount")
        machine.succeed("systemctl show -p Requires --value media-layout.service | grep -q srv-media.mount")

    with subtest("fstrim timer is on"):
        machine.succeed("systemctl is-enabled fstrim.timer")

    with subtest("cap holds and root keeps its space"):
        machine.fail("dd if=/dev/zero of=/srv/media/downloads/fill bs=1M 2>&1")
        machine.succeed("df --output=avail -B1M / | tail -1 | awk '$1 > 1000 {ok=1} END {exit !ok}'")
        machine.succeed("rm /srv/media/downloads/fill")

    with subtest("reboot mounts the same image, not a new one"):
        machine.succeed("echo keep > /srv/media/music/marker && sync")
        machine.shutdown()
        machine.start()
        machine.wait_for_unit("media-layout.service")
        machine.succeed("grep -qx keep /srv/media/music/marker")
  '';
}
