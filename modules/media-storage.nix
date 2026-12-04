# Media (movies, shows, music) lives on /srv/media: an ext4 filesystem inside a sparse image file,
# /srv/media.img, on the internal SSD. The image size is a hard cap: when it is full, writes to
# /srv/media fail and the root filesystem keeps its free space. One filesystem, so downloads can be
# hardlinked into the library folders. /srv is not backed up (music joins the backup later).
# The image is created once and never reformatted. A broken mount does not stop the boot.
{ config, lib, pkgs, ... }:
let
  image = "/srv/media.img";
in
{
  options.indehome.media.imageSize = lib.mkOption {
    type = lib.types.str;
    default = "256G";
    description = "Size of the media image (truncate -s syntax). Only used when the image is first created.";
  };

  config = {
    # Fixed gid, so files keep their group when the disk moves to the enclosure or another machine.
    users.groups.media.gid = 2000;
    users.users.home.extraGroups = [ "media" ];

    # Creates the image once. Runs before local-fs.target, so no default dependencies
    # (they would order it after sysinit.target: a cycle).
    systemd.services.media-image = {
      description = "Create the media image if it does not exist";
      unitConfig.DefaultDependencies = false;
      after = [ "systemd-remount-fs.service" ];
      path = [ pkgs.coreutils pkgs.e2fsprogs ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        [ -e ${image} ] && exit 0
        # Built under another name and moved at the end, so a crash never leaves a half-made image.
        rm -f ${image}.new
        mkdir -p /srv
        truncate -s ${config.indehome.media.imageSize} ${image}.new
        mkfs.ext4 -q -F -m 0 -L media ${image}.new
        # On disk before the rename, and the rename on disk before the mount: a power cut must
        # never leave a /srv/media.img that exists but holds no filesystem.
        sync ${image}.new
        mv ${image}.new ${image}
        sync /srv
      '';
    };

    # A systemd mount unit rather than fileSystems: only multi-user.target wants it, so a failure
    # can't stop the boot (and VM tests don't replace it with their own fileSystems).
    systemd.mounts = [{
      description = "Media filesystem (capped image)";
      what = image;
      where = "/srv/media";
      type = "ext4";
      options = "loop";
      requires = [ "media-image.service" ];
      after = [ "media-image.service" ];
      wantedBy = [ "multi-user.target" ];
    }];

    # Folders and group, only once the image is mounted (never on the bare root filesystem).
    systemd.services.media-layout = {
      description = "Media folders and group";
      wantedBy = [ "multi-user.target" ];
      unitConfig.RequiresMountsFor = "/srv/media";
      path = [ pkgs.coreutils ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        for d in /srv/media /srv/media/downloads /srv/media/movies /srv/media/tv /srv/media/music; do
          install -d -o root -g media -m 2775 "$d"
        done
      '';
    };

    # Gives deleted space back to the SSD (the loop device passes discards to the sparse file).
    services.fstrim.enable = true;
  };
}
