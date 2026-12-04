# Two capped images on the internal SSD, each an ext4 filesystem inside a sparse file:
#   /srv/media.img (256G) at /srv/media: downloads, movies, tv
#   /srv/music.img (100G) at /srv/music: library, downloads
# The image size is a hard cap: when it is full, writes there fail and the root filesystem keeps
# its free space. Downloads sit inside the same image as their library, so imports can hardlink.
# Neither image is in the backup; music is uploaded to Drive separately (media step 9).
# Each image is created once and never reformatted. A broken mount does not stop the boot, and
# does not affect the other image.
{ config, lib, pkgs, ... }:
let
  cfg = config.indehome;

  mkImage = { name, size, folders }:
    let
      image = "/srv/${name}.img";
      mountPoint = "/srv/${name}";
    in
    {
      # Creates the image once. Runs before local-fs.target, so no default dependencies
      # (they would order it after sysinit.target: a cycle).
      systemd.services."${name}-image" = {
        description = "Create the ${name} image if it does not exist, and check it";
        unitConfig = {
          DefaultDependencies = false;
          RequiresMountsFor = "/srv";
        };
        after = [ "systemd-remount-fs.service" ];
        # The mount Requires= this unit: restarting it on a deploy would unmount the image under
        # running apps. It only matters at boot, so a changed script waits for the next boot.
        restartIfChanged = false;
        path = [ pkgs.coreutils pkgs.e2fsprogs pkgs.util-linux ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          if [ ! -e ${image} ]; then
            # Built under another name and moved at the end, so a crash never leaves a half-made image.
            rm -f ${image}.new
            mkdir -p /srv
            truncate -s ${size} ${image}.new
            mkfs.ext4 -q -F -m 0 -L ${name} ${image}.new
            # On disk before the rename, and the rename on disk before the mount: a power cut must
            # never leave an image that exists but holds no filesystem.
            sync ${image}.new
            mv ${image}.new ${image}
            sync /srv
          fi
          # Never check an image that is in use (attached to a loop device): only at boot, before the mount.
          if [ -n "$(losetup -j ${image})" ]; then
            echo "${image} is in use; not checking it"
            exit 0
          fi
          # Preen: repairs what is safe to repair. 0 = clean, 1 = repaired; anything else fails this
          # unit, so the image is not mounted and the error stays in the journal for a hand repair.
          rc=0
          e2fsck -p ${image} || rc=$?
          [ "$rc" -le 1 ] || { echo "e2fsck -p ${image} exited $rc: not mounting it; repair by hand (e2fsck -f ${image})"; exit 1; }
        '';
      };

      # A systemd mount unit rather than fileSystems: only multi-user.target wants it, so a failure
      # can't stop the boot (and VM tests don't replace it with their own fileSystems).
      systemd.mounts = [{
        description = "${name} filesystem (capped image)";
        what = image;
        where = mountPoint;
        type = "ext4";
        options = "loop";
        requires = [ "${name}-image.service" ];
        after = [ "${name}-image.service" ];
        wantedBy = [ "multi-user.target" ];
      }];

      # Folders and group, only once the image is mounted (never on the bare root filesystem).
      systemd.services."${name}-layout" = {
        description = "${name} folders and group";
        wantedBy = [ "multi-user.target" ];
        unitConfig.RequiresMountsFor = mountPoint;
        path = [ pkgs.coreutils ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          for d in ${lib.concatStringsSep " " ([ mountPoint ] ++ map (f: "${mountPoint}/${f}") folders)}; do
            install -d -o root -g media -m 2775 "$d"
          done
        '';
      };
    };
in
{
  options.indehome = {
    media.imageSize = lib.mkOption {
      type = lib.types.str;
      default = "256G";
      description = "Size of the media image (truncate -s syntax). Only used when the image is first created.";
    };
    music.imageSize = lib.mkOption {
      type = lib.types.str;
      default = "100G";
      description = "Size of the music image (truncate -s syntax). Only used when the image is first created.";
    };
  };

  config = lib.mkMerge [
    {
      # Fixed gid, so files keep their group when a disk moves to the enclosure or another machine.
      users.groups.media.gid = 2000;
      users.users.home.extraGroups = [ "media" ];

      # Gives deleted space back to the SSD (the loop devices pass discards to the sparse files).
      services.fstrim.enable = true;
    }
    (mkImage { name = "media"; size = cfg.media.imageSize; folders = [ "downloads" "movies" "tv" ]; })
    (mkImage { name = "music"; size = cfg.music.imageSize; folders = [ "library" "downloads" ]; })
  ];
}
