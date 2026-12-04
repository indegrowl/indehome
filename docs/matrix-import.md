# Matrix import runbook (phase 2)

Reference for the one-time import of the WhatsApp and Telegram history into Matrix. The owner is
guided through it live, one step at a time; this page is the reference, not the script.

Design: `docs/superpowers/specs/2026-12-04-matrix-design.md`, "Phase 2: the chat". Plan:
`docs/superpowers/plans/2026-12-04-matrix-phase2.md`, Task 9.

## The pieces

| Where | What |
|---|---|
| Desktop | `scripts/matrix-build.sh prepare / start / ssh / dump / stop`: the build VM (laptop's exact Synapse and Postgres, MAS off, appservice on, no network out), in the Podman Nix container with KVM. |
| Desktop, work folder | `~/private/matrix-build/` (0700): tokens, registration, runtime config, SSH key, `snapshot.dump` + `snapshot.id` + `signing.key` + `media_store_seed/` (from the laptop), `config.json`, `state.sqlite` (the import's progress), the VM disk `matrix-build.qcow2`, and the results `build.dump`, `build.snapshot-id`, `media_store/`. Holds the whole chat and a copy of the signing key: never in the repo, deleted after the handover. |
| Desktop, sources (read-only in the VM) | `~/ChatExport_2026-12-04/` → `/src/telegram`, `~/private/whatsapp/` → `/src/whatsapp`. |
| In the VM | `matrix-import measure / import / check`, reading `/work/config.json`. |
| Laptop (root) | `matrix-move snapshot / apply BUILD_DIR / rollback / done / thaw`, files in `/var/lib/matrix-move/`. `mas-admin <mas-cli args>`. |

## Rules that keep it safe

- **The freeze.** `matrix-move snapshot` stops Synapse and keeps it stopped (`frozen`: no reboot,
  deploy or secret change can start it) until `apply`, `rollback` or `thaw`. Chat on Matrix is
  down for the whole build. Don't push to `main` between snapshot and apply.
- **One snapshot, one build.** `apply` takes only a build of the current snapshot
  (`build.snapshot-id` = the laptop's `snapshot.id`), and only while frozen. `thaw`, a successful
  `rollback` and `done` retire the snapshot (renamed `*.retired-<time>`). A new move starts with a
  new snapshot and a **fresh work folder**.
- **Never resume after an unclean VM stop.** The build's Postgres doesn't flush. If the desktop
  crashed, the VM was killed, or `stop` says it had to kill it: start over with a fresh work
  folder (`start` refuses to resume without `clean-shutdown`).
- **Never edit or post in the built room on the desktop.** Only `matrix-import` posts there.
- Every long step shows progress and the time remaining.
- Nothing prints message text, captions, file names, phone numbers or JIDs: only source IDs,
  counts, months and Matrix IDs.

## Space

- Desktop: about 2 × media (the VM disk and `media_store/`) + the seed + 2 × the database.
  `matrix-import measure` prints its estimate next to the free space.
- Laptop: `BUILD_DIR` holds `build.dump` + `media_store/` (~12 GB + the dump); the media is then
  copied into Synapse's media store (~12 GB more). Put `BUILD_DIR` at `/var/tmp/matrix-build`
  (the nightly backup copies `/home` and `/var/lib`, not `/var/tmp`) and delete it after `apply`.
  Retired snapshots stay in `/var/lib/matrix-move/` until deleted after the handover.

## config.json (0600, written by Claude)

```json
{
  "homeserver": "http://127.0.0.1:8008",
  "as_token_file": "/work/as_token",
  "state": "/work/state.sqlite",
  "telegram": {"export": "/src/telegram", "people": {"user<owner id>": "owner", "user<bhavana id>": "bhavana"}},
  "whatsapp": {"db": "/src/whatsapp/decrypted/msgstore.db",
               "media_root": "/src/whatsapp/2026-12-04/WhatsApp",
               "chats": ["<older chat JID>", "<newer chat JID>"]},
  "limit": null
}
```

For the dry run, `"limit": 300` (so `check` compares against the same 300 per source).

## The sequence

1. **Deploy** (push `main`; comin applies it). The laptop gets `matrix-move`, `mas-admin`, the
   512 MB upload limit and Synapse's start guards; Synapse restarts once.
2. **Versions match:** the laptop's running Synapse and Postgres store paths equal
   `nix eval .#nixosConfigurations.matrix-build.config.services.matrix-synapse.package.outPath`
   (and `…postgresql.package.outPath`). If not, stop: the laptop is behind `main`.
3. **Delete the phase 1 test rooms** (`throwaway`, `call test`, …):
   `mas-admin manage issue-compatibility-token indegrowl --yes-i-want-to-grant-synapse-admin-privileges`,
   then for each room `DELETE /_synapse/admin/v2/rooms/<id>` with `{"purge": true}` on
   `127.0.0.1:8008`, poll `GET /_synapse/admin/v2/rooms/delete_status/<delete_id>`, then
   `POST /_matrix/client/v3/logout` with that token on MAS (`127.0.0.1:8090`: Synapse has no
   logout of its own under MAS).
4. **Prepare the desktop:** `MATRIX_SERVER_NAME=<matrix_domain> scripts/matrix-build.sh prepare`.
5. **Snapshot** (laptop): `sudo matrix-move snapshot`. Copy `/var/lib/matrix-move/snapshot.dump`,
   `snapshot.id`, `signing.key` and Synapse's media store (as `media_store_seed/`) into the work
   folder.
6. **Build:** `scripts/matrix-build.sh start` (restores the snapshot on first boot, with progress),
   `scripts/matrix-build.sh ssh matrix-import measure` (pre-flight counts must be zero),
   `… ssh matrix-import import` (rerun to resume after a clean stop),
   `… ssh matrix-import check` (exit 0: counts match, no duplicates),
   `scripts/matrix-build.sh dump`, `scripts/matrix-build.sh stop`.
7. **Move:** copy `build.dump`, `build.snapshot-id` and `media_store/` to the laptop's
   `/var/tmp/matrix-build/`, then `sudo matrix-move apply /var/tmp/matrix-build`.
8. **Check on the phones** (Element X as `@indegrowl`, Element Web as `@lunastixx`).
9. **Dry run:** steps 4–8 with `"limit": 300`, then `sudo matrix-move rollback`, open both clients
   (Element Web: Settings → Help → "Clear cache and reload"), delete the work folder. Repeat until
   it's right.
10. **Real run:** steps 4–8 with a fresh work folder and `"limit": null`. When everything checks out:
    `sudo matrix-move done`, delete `/var/tmp/matrix-build`.

## If something goes wrong

| Situation | Do |
|---|---|
| Anything looks wrong after `apply` | `sudo matrix-move rollback` (back to the snapshot; Synapse starts). |
| `apply` failed | Synapse stays stopped. Fix and run `apply` again, or `rollback`. |
| The build is abandoned | `sudo matrix-move thaw` (Synapse starts on the untouched database; the snapshot is retired). |
| `snapshot` failed | Synapse stays stopped: `thaw`, or `snapshot` again. |
| Import stopped with an error | It names only a source ID and the last recorded one. Fix, then rerun `import` (it resumes). |
| VM stopped uncleanly | Fresh work folder, start again from step 4. |
| `check` reports a mismatch or duplicates | Don't move it. Fresh work folder after the cause is fixed. |
