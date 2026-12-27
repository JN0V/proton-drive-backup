<!-- workline
sources:
  - bin/proton-drive-find.sh
checked: b934c55
judged-in-parts: dbee910
-->
# Searching the Drive

Part of [proton-drive-backup](README.md).

The CLI has no search command, so `proton-drive-find.sh` walks the remote tree
with `filesystem list` and matches locally. One API call per folder, around
1.5 s each — far too slow to repeat, so the walk is cached in an index and
searches read from that.

Budget the first walk accordingly: on a Drive of 2 263 folders and 68 367
nodes it took **1 h 35 min** and produced an 8 MB index. A later refresh of the
same Drive, grown to 2 388 folders and 70 366 nodes, took 1 h 40 min, and one
of 2 736 folders and 72 025 nodes 1 h 38 min with CLI 0.9.0. Since the index
gained a size and a digest column it weighs around 11 MB. Searches
against it return in about 60 ms.

```bash
proton-drive-find.sh --refresh        # build the index (slow, occasional)
proton-drive-find.sh invoice 2024     # instant, offline
```

```
  index from 2026-08-08 09:12

  f    317K  2024-03-23  /my-files/drive/admin/invoice-2024-03.pdf
  d       -  2024-01-08  /my-files/drive/invoices 2024

  2 result(s).
```

Every term must appear in the path, case-insensitively, as a plain substring —
so `invoice 2024` also matches a file named `invoice.pdf` sitting inside a
folder named `2024`. `--type f|d` narrows to files or folders, `--path` to a
subtree, `--all` widens to the shared and device roots. Deleted files stay out
of every result unless you ask for them with `--path /trash`.

The index is **never refreshed automatically**; its age is printed at every
search and flagged past 7 days. `--live` skips it entirely and walks the Drive
on the spot, which is slow but always current.
`--refresh --path /my-files/drive` walks that folder alone and replaces only
its part of the index: the rest is kept, and so is the age shown, since the
rest is still that old. A plain `--refresh` walks again every root the index
covers (the shared ones too, after `--all`), and resets the age.
A folder a refresh could not list is named at every search and `--have` that
reaches it, as missing from the index, until a refresh lists it again.

`--have` answers the opposite question — *is this local file already on the
Drive?* — on content rather than on name:

```bash
proton-drive-find.sh --have ~/Downloads/*.pdf
```

```
  on Drive   /home/you/Downloads/invoice-2024-03.pdf
               /my-files/drive/admin/invoice-2024-03.pdf
  ABSENT     /home/you/Downloads/quote-2026.pdf
```

Empty files are reported as `empty` rather than found: every zero-byte file
shares one digest, so a match against another empty file on the Drive says
nothing — and this answer is meant to be safe to feed into a deletion.
The index's age is printed here too, on the error output before the verdicts,
as at every search: a file deleted from the Drive since the last refresh still
counts as on Drive until the next one.

It hashes each file and looks the digest up in the index (see *The index keeps
the plaintext size and a digest* in [Design notes](README-design-notes.md)).
Offline, instant, and blind to names: a file renamed on either side still
matches, and two unrelated files that happen to share a name do not. Exit
status is 0 only when every file was found, so it composes into a script that
deletes local copies once they are safely remote. An index built before the
digest column existed is refused with a pointer to `--refresh`.

`--paths` prints bare paths for piping:

```bash
proton-drive-find.sh --paths report.pdf \
  | xargs -r -d '\n' sh -c 'proton-drive filesystem download "$@" ~/Downloads' _
```

Two details that both bite: `filesystem download` takes the remote paths
**first** and the local folder **last**, so a bare `xargs … download ~/Downloads`
passes the destination as the first path and the CLI answers
`EACCES … mkdir /my-files`. And remote paths routinely contain spaces, hence
`-d '\n'` rather than the default word splitting.

`--trash` shows where the trash sits, per top-level folder of `--path`
(default `/my-files`). It needs CLI 0.9.0 and a fresh index:

```bash
proton-drive-find.sh --trash
```

```
  index from 2026-10-07 08:47

     items      size  folder
     12090      1.2G  /my-files
     11804      399M  /my-files/drive
       240       17M  /my-files/papers

  Freed by: proton-drive filesystem empty-trash (irreversible)
```

The first line is the whole subtree, the others its folders, largest first.
It costs one `filesystem size` call per top-level folder — 4 minutes on the
Drive above, seconds with `--path` on a single folder. See *Trashed nodes stay
under their parent* in [Design notes](README-design-notes.md) for how the
figure is obtained.

Note that anything backed up *from this machine* is already local, where `find`
is faster. Remote search earns its keep on what did not come from here: uploads
from a phone, additions made through the web app, older content.
