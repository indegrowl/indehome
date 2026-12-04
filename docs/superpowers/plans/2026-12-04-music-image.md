# Music image (media step 1c) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A second capped image, `/srv/music.img` (100 GB) mounted at `/srv/music` with `library/` and `downloads/`, built exactly like the media image; `/srv/media` loses its `music` folder.

**Architecture:** `modules/media-storage.nix` gets one internal helper that produces the three units for an image (`<name>-image.service`, `srv-<name>.mount`, `<name>-layout.service`), called twice. The existing VM test grows music subtests. The music upload to Drive is not in this plan (step 9).

**Tech Stack:** NixOS 26.11 flake, systemd mount/oneshot units, e2fsprogs, `pkgs.testers.runNixOSTest`; Nix through `scripts/nix.sh`.

**Spec:** `docs/superpowers/specs/2026-12-04-media-stack-design.md`, section "Step 1c".

## Global Constraints

- Every guarantee of step 1a holds for both images: created once and never reformatted, `sync` before and after the rename, a mount that is only wanted by `multi-user.target` (never blocks boot), layout only after its own mount (`RequiresMountsFor`).
- Music: `/srv/music.img`, **100G**, mounted at `/srv/music`, folders `library downloads`, `root:media 2775`. Media: `/srv/media.img`, **256G**, folders `downloads movies tv` (no `music`).
- Unit names on the laptop stay `media-image.service`, `srv-media.mount`, `media-layout.service` (already live); the new ones are `music-image.service`, `srv-music.mount`, `music-layout.service`.
- Neither image is in the restic backup (`paths` stays `["/home","/var/lib"]`).
- A `git push` is a deploy: only with the owner's go-ahead.

## Review Focus

1. **The live media image after this deploy** — the refactor must not rename its units or change its creation path, so `/srv/media` keeps its data and is not recreated. (Task 1: options check pins `What=/srv/media.img`; Task 2: a marker file on the laptop survives the deploy.)
2. **One image broken, the other fine** — a failed music mount must not stop `/srv/media` (or the reverse). (Task 1 test: the two layout services require only their own mount.)
3. **Hardlinks across images** — they fail by nature; music's downloads must be inside the music image. (Task 1 test: hardlink `downloads/` → `library/` inside `/srv/music`.)
4. **The old `/srv/media/music` folder** — it is empty on the laptop; it is removed once by hand, only if empty (`rmdir`, never `rm -r`). (Task 2.)
5. **Disk floor** — both images full leaves the root filesystem ~77 GB; nothing to test now, note only.

---

### Task 1: Second image in the module, VM test first

**Files:**
- Modify: `modules/media-storage.nix`
- Modify: `tests/media-storage.nix`
- Modify: `tests/media-storage-options.sh`

**Interfaces:**
- Produces: option `indehome.music.imageSize` (str, default `"100G"`); units `music-image.service`, `srv-music.mount`, `music-layout.service`. Step 9 makes the upload service `RequiresMountsFor = /srv/music`.

- [ ] **Step 1: Extend the VM test.** Node sets `indehome.music.imageSize = "512M"` (keep media at `"1G"`, `diskSize = 4096`). Wait for both `media-layout.service` and `music-layout.service`. Add / change subtests:

```python
with subtest("music image is its own ext4 loop mount"):
    machine.succeed("findmnt -no FSTYPE /srv/music | grep -qx ext4")
    machine.succeed("test \"$(findmnt -no SOURCE /srv/music)\" != \"$(findmnt -no SOURCE /srv/media)\"")
    machine.succeed("test ! -e /srv/music.img.new")
with subtest("folders: root:media, 2775"):
    for d in ["/srv/media", "/srv/media/downloads", "/srv/media/movies", "/srv/media/tv",
              "/srv/music", "/srv/music/library", "/srv/music/downloads"]:
        machine.succeed(f"test \"$(stat -c '%U:%G %a' {d})\" = 'root:media 2775'")
    machine.fail("test -e /srv/media/music")
with subtest("music hardlink from downloads into library"):
    machine.succeed("su home -c 'echo x > /srv/music/downloads/a && ln /srv/music/downloads/a /srv/music/library/a'")
    machine.succeed("test \"$(stat -c '%h %G' /srv/music/library/a)\" = '2 media'")
with subtest("each layout requires only its own mount"):
    machine.succeed("systemctl show -p Requires --value music-layout.service | grep -q srv-music.mount")
    machine.fail("systemctl show -p Requires --value music-layout.service | grep -q srv-media.mount")
    machine.fail("systemctl show -p Requires --value media-layout.service | grep -q srv-music.mount")
    machine.fail("systemctl show -p Requires --value local-fs.target | grep -q srv-music.mount")
with subtest("music cap holds"):
    machine.fail("dd if=/dev/zero of=/srv/music/downloads/fill bs=1M 2>&1")
    machine.succeed("rm /srv/music/downloads/fill")
```

The existing media subtests stay (the "folders" one is replaced by the one above; the marker-after-reboot subtest also writes and checks a marker in `/srv/music/library`).

- [ ] **Step 2: Run it, expect FAIL.**
Run: `scripts/nix.sh nix build .#checks.x86_64-linux.media-storage -L`
Expected: FAIL at "music image is its own ext4 loop mount" (option `indehome.music.imageSize` does not exist → evaluation error is also an acceptable RED).

- [ ] **Step 3: Refactor `modules/media-storage.nix`.** A `let`-bound helper `mkImage = { name, size, folders }: { … }` returning `systemd.services."${name}-image"`, `systemd.services."${name}-layout"` and one `systemd.mounts` entry, with bodies exactly as today but parameterized (image `/srv/${name}.img`, mount `/srv/${name}`, mkfs label `${name}`). `config = lib.mkMerge [ common (mkImage { name = "media"; size = …media.imageSize; folders = [ "downloads" "movies" "tv" ]; }) (mkImage { name = "music"; size = …music.imageSize; folders = [ "library" "downloads" ]; }) ]`, where `common` keeps the group, `home` in `media`, and `fstrim`. Update the header comment (two images, no media backed up, music uploaded separately in step 9).

- [ ] **Step 4: Run the VM test, expect PASS.** Same command; all subtests finish.

- [ ] **Step 5: Options check.** Add to `tests/media-storage-options.sh`: `What=/srv/music.img` in `srv-music.mount`, `indehome.music.imageSize` = `"100G"`; keep the media checks. Run: `scripts/nix.sh sh tests/media-storage-options.sh` and `scripts/nix.sh sh tests/backup-options.sh` → all `ok`. Run `scripts/nix.sh nix flake check -L` → passes.

- [ ] **Step 6: Commit** `feat: separate 100G music image at /srv/music` (with the spec update already in the tree: `docs: music image and Drive upload design`, as its own commit first).

---

### Task 2: Deploy and check on the laptop

- [ ] **Step 1: Before the push:** `ssh home@192.168.1.5 'df -h / ; ls -A /srv/media/music | wc -l; echo keep > /srv/media/downloads/.marker'` → ~430 GB free, `0` files in `music`, marker written.
- [ ] **Step 2: Ask the owner for the go-ahead**, then `git push` (pre-push leak check must pass). Wait until `ssh home@192.168.1.5 'systemctl is-active srv-music.mount music-layout.service'` → `active active`.
- [ ] **Step 3: Verify:** `findmnt -no SOURCE,FSTYPE,SIZE /srv/media /srv/music` → two loop devices, ext4, ~251G and ~98G; `stat -c '%U:%G %a %n' /srv/music /srv/music/*` → `root:media 2775`; `cat /srv/media/downloads/.marker` → `keep` (media image not recreated), then remove the marker; a hardlink `downloads/` → `library/` in `/srv/music` shows link count `2`, then remove both.
- [ ] **Step 4: Remove the old folder** (owner types the sudo password): `ssh -t home@192.168.1.5 'sudo rmdir /srv/media/music'` → no output; `rmdir` refuses if anything is inside.
- [ ] **Step 5: Reboot check, only with the owner's OK:** `ssh -t home@192.168.1.5 'sudo systemctl reboot'`; when back, both mounts active and folders intact.
- [ ] **Step 6:** Mark step 1c built in the spec; commit `docs: media step 1c built`; push with the owner's go-ahead (docs only).
