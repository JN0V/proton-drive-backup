<!-- workline
sources:
  - bin/proton-drive-backup.sh
  - bin/proton-drive-backup-check.sh
  - bin/proton-drive-find.sh
  - systemd/proton-drive-backup.timer
checked: b934c55
judged-in-parts: c1cbfc1
-->
# Design notes

Part of [proton-drive-backup](README.md).

The points below are counter-intuitive and were each established by testing
against the real CLI.

**Conflict strategies are mandatory.** Without `--file-conflict-strategy` and
`--folder-conflict-strategy`, the CLI asks an interactive question and a systemd
service would hang until its timeout.

**`replace` trashes, `create-new-revision` does not.** For files the backup uses
`create-new-revision`, added in CLI 0.8.0. `replace` — the only sane option
before it — trashes the remote file and uploads a *new node*: measured against
the real CLI, a modified file came back with a different UID, its creation date
reset, and the previous copy sitting in the trash. Repeated daily that fills the
trash and burns quota until an `empty-trash`, and no version history survives.
`create-new-revision` keeps the node and stacks a revision on it: same UID, same
creation date, previous content still reachable. Files whose content has not
changed are still skipped outright, so unmodified files gain no revision.

Two measurements worth knowing before assuming revisions are free. They are
**not**: after a second upload the node's `totalStorageSize` is the sum of both
revisions, so storage is consumed either way. What differs is that revisions
**survive `empty-trash`**, where everything `replace` had pushed into the trash
does not — emptying the trash destroys those older versions for good. Revisions
are a version history; a full trash is only a bill.

**Strategy names changed in 0.8.0**, which is why earlier CLIs are refused
rather than tolerated. `keep-both` became `rename`, `merge` disappeared for
files, the download side spells local overwrite `remove` where the upload side
spells remote overwrite `replace`, and the `-c/--conflict-strategy` catch-all
was dropped. A wrong value fails before any transfer, with exit code 1.

**Thumbnail fallback.** A single file with an image extension but invalid
content (corrupt, truncated, misnamed) fails *the entire batch*. The script
detects that specific error and retries only that batch with
`--skip-thumbnails`, rather than disabling thumbnails everywhere.

**200 entries per upload call.** A folder is sent 200 entries at a time: one
call holding tens of thousands of paths overflows Linux's 2 MB limit on
arguments and never starts, while 200 paths of 4 096 bytes, the longest
allowed, stay under half of it. A failed call does not stop the next ones; the
folder counts as one failed destination unless every call succeeded.

**Remote rename detection.** The CLI addresses nodes by path only — passing a
UID yields `Path "<uid>" not supported`. A folder renamed on the Drive side
leaves its path vacant, and a naive backup would recreate it and re-upload
everything, splitting the content between the old folder and a new one. The
script records each destination's UID and **stops** that destination instead of
recreating it. When a lookup fails, the script asks the Drive whether it
answers at all (`filesystem list /my-files`, as at start-up): if it does not,
as on a connection dropped mid-run, the folder is not taken for missing; that
destination is logged as *Proton Drive unreachable*, its UID kept, and the next
run backs it up.

**`create-folder` is not idempotent**: it fails when the name already exists.
Hence a `filesystem info` probe at every level of the tree.

**An empty source is an error.** When the source sits on a separate disk that
fails to mount, the bare mount point is an empty directory, and backing up
nothing every day would look like success until the watchdog noticed three days
later. A source with no entry at all is therefore reported as a critical failure
(a dry run just shows the empty plan), and so is one that cannot be read.
For one folder of the source, the two are told apart: a folder that is readable
and empty is skipped, and the run can still succeed; a folder that cannot be
read lists no entry either, yet is not empty, so it counts as a failed
destination. The log and the notification name it, the run exits 1 and
`last-success` is not written, under `--only` too. Its rename fingerprint is
kept, so a folder renamed on the Drive in the meantime still raises the alert
once it is readable again. A dry run leaves it out of its plan.
One folder is the exception: a `lost+found` directly under the source that
cannot be read, the file system's own folder at the root of an ext4 disk,
readable by root only. It holds none of your files, so it is skipped, the log
says so, and the run can still succeed. Readable, it is backed up like any
other folder.

**Success timestamp requires total success.** A partial failure does not write
`last-success`, otherwise the watchdog would believe the whole set is current.

**Separate watchdog.** If the backup timer stops firing, a check hosted inside
the backup script would never run. Hence an independent systemd unit. When the
Drive answers but nothing succeeded, it names the last run's outcome from the
log rather than assuming a declined prompt, which cannot happen with `--yes`.
Every run logs how it ended, dry runs included; a run with no ending was cut
short — its timeout, a kill, a shutdown — and is reported as such rather than
by reaching back to an older outcome.

**Unreachable is not signed out.** The session probe is a network call, and the
CLI answers a dead session and an out-of-reach API the same way: exit 1, with
the reason printed on *stdout*. Since the timer is `Persistent=`, a missed run
fires the instant the machine wakes, seconds before the wifi is back — enough
to demand a new `auth login` for a session that never expired. The probe is
therefore retried (5 tries, 20 s apart, 60 s each) while the failure still
reads as a missing network, and the run is then *postponed* — a plain
notification and exit 0, since an absent network is neither a failed unit nor
anything to fix. Only a failure worded otherwise blames the session. The
watchdog draws the same distinction before naming a cause.

**Content-level delta is native.** Since CLI 0.7.0, files with identical content
are skipped automatically; only real changes are uploaded.

**The CLI checks for its own updates.** Since 0.8.0, `proton-drive version` adds
a line — `You are running the latest version.` or `A newer version is available:
X (you have Y).` — so the script reads its output instead of scraping the
download page, and reports the update in the confirmation prompt. That line
costs an HTTP request, hence the `timeout` wrapper: an update check must never
hold up a backup.

**Photos cannot be searched by name.** `/photos` is advertised as a root but
`filesystem list /photos` answers `Path type photos is not supported`. The
dedicated `photo timeline` returns node UIDs and capture times and no names, and
feeding one of those UIDs back to `filesystem info` hits the same
path-only restriction as everywhere else. Only photo copies living inside the
`/my-files` tree appear in the index.

**The stored size is not the file's size, and the gap has two causes.**
`totalStorageSize` — what `filesystem list` reports first — exceeds the
plaintext size by:

- **encryption**, an exact 59 bytes per 4 MiB block (53 on revisions written by
  an older SDK). Perfectly regular: a 20 MB PDF over 5 blocks is 295 bytes
  larger, every time.
- **a thumbnail**, for images, audio and video only. Not a small constant but
  **5 to 10 % of the file**: a 451 279-byte JPEG is stored as 476 948, a 5 MB
  photo can gain 500 KB.

The first is what a sample of PDFs shows, and it is misleading on its own: it
suggests the stored size is *nearly* the real one, and a model built on it
declares every photo and every MP3 modified. Both corrections are needed, and
even then an exact size match is not identity — two unrelated PDFs here shared
a byte count of 33 201.

None of which matters any more, because the real size is available directly.

**The index drops UIDs.** Storing them would be four fifths of the file for no
benefit: nothing can consume a UID, since the CLI only addresses nodes by path.

**The index keeps the plaintext size and a digest.** `filesystem list -j`
returns, per node, `activeRevision.claimedSize` — the size before encryption —
and `activeRevision.claimedDigests.sha1`, the sha1 of that plaintext. Both come
from the call the walk already makes, so they cost no extra request and about
40 bytes per file. The digest was verified against local files: exact.

That turns the index from a name catalogue into a content catalogue, and it is
what makes `--have` possible. Note `sha1Verified: false` in the CLI's output:
the digest is claimed by whichever client uploaded the revision, not recomputed
server-side. For "did this file come from here?" that is precisely the right
guarantee; it is not a defence against a tampered server.

**Trashed nodes stay under their parent.** `filesystem list` hides a trashed
node, but `filesystem size` — added in CLI 0.9.0 — still counts it under the
folder it was deleted from: "all active and trashed descendants". The index
holds only the active ones, so the difference between the two, in nodes and in
stored bytes, is the trash. That is why `--trash` needs a fresh index: a node
deleted since the last refresh is still counted as active, and a figure that
comes out negative is skipped with a pointer to `--refresh` rather than shown.

**A truncated index is worse than none.** The walk writes to a temporary file
and moves it into place at the end, so a run interrupted halfway leaves the
previous index intact rather than a partial one that later searches would
quietly trust. For the same reason, an unlistable folder is reported and
counted, never skipped in silence.
