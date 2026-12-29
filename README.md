# emrs-dirdiff

Compare two directory trees in Emacs and act on the differences, in the
manner of `ztree-diff`. A Rust module built on
[emrs](https://github.com/tohammer/emrs) walks and compares the trees off
the Emacs thread. The buffer opens at once, fills in while the comparison
runs, and the comparison can be stopped.

See the [version 1 spec](docs/specs/2026-10-14-emrs-dirdiff-v1.md) and
[`docs/architecture.md`](docs/architecture.md) for the design.

## Status

Version 1 is implemented: both commands, the tree and section views,
filters, marks, copy, delete, rescans and the transient menu.

Checked automatically:

- `cargo test` (the Rust module) passes.
- The ERT suite (`tests/run-ert.sh`) passes in batch mode in CI on Linux
  and macOS with Emacs 30.1 and 31.1, and the release workflow runs it
  against each released module file.

Checked on Linux with Emacs 31.1 (2026-10-14). In a GUI frame driven by a
script that exported screenshots of the frame:

- The tree and the section view in the default theme, `modus-operandi`
  and `modus-vivendi`.
- The `?` menu, the diff buffer (`RET`) and ediff (`e`) from the buffer.
- Two trees of 100,000 files: the whole comparison, including Emacs's
  handling of the results, took 0.50 s against 1.00 s for `diff -rq`, and
  Emacs's event loop never paused more than 30 ms.

In a terminal frame (`emacs -nw`, `xterm-256color`), driven by real
keystrokes through a pseudo-terminal: navigation, folding, the section
view, the menu, the name filter, copy with its prompt, delete of a
one-sided file and the diff buffer. All glyphs (`▾ ▸ ↔ → − ·`) display.

Not checked by hand: Emacs 30.1 and macOS (only the automated suite runs
there).

In Emacs's default theme, `diff-changed` has no colour, so changed
entries are marked only by their `M`; themes that colour diff-mode, such
as the modus themes, colour them too.

Windows is untested. Remote directories are not supported.

## Installation

Requirements:

- Emacs 30.1 or later, built with module support (`module-file-suffix` is
  non-nil).
- The `emrs` Elisp package: `elisp/emrs.el` and `elisp/emrs-install.el` of
  the [emrs repository](https://github.com/tohammer/emrs).
- Rust 1.88 or later and `cargo`, only to build the module yourself: for a
  checkout of `master` (a `-snapshot` version, which has no release) or a
  platform without a release file.

The module comes from emrs's installer, `emrs-install.el`. On the first
command that needs it, the installer uses, in this order:

1. The module installed for this version under
   `emrs/modules/emrs-dirdiff/<version>/` under `user-emacs-directory`, or
   `emrs-dirdiff-module` plus `module-file-suffix` on `load-path`.
2. For a released version, the
   [release](https://github.com/tohammer/emrs-dirdiff/releases) file for
   your platform (Linux x86-64 and aarch64 with glibc 2.28 or later, macOS
   on Apple silicon), after asking, checked against the release's
   `SHA256SUMS`.
3. A `cargo build --release` in the package's checkout, after asking. The
   build runs in the buffer `*emrs-install emrs-dirdiff*`; run the command
   again when it is done. When the sources are newer than a local build,
   the installer offers to rebuild it.

`M-x emrs-install-module` installs the module again, `M-x
emrs-install-build` builds it, and `M-x emrs-install-clean` deletes
versions no longer used. Whether to download without asking
(`emrs-install-download`), the install directory and the cargo program
are user options of emrs; see its
[installer reference](https://github.com/tohammer/emrs/blob/master/docs/user/distributing.md#installer-reference).
Emacs cannot unload a module: restart it to use a new build.

### Doom Emacs (straight)

In `packages.el`:

```elisp
(package! emrs
  :recipe (:host github :repo "tohammer/emrs" :files ("elisp/*.el")))
(package! emrs-dirdiff
  :recipe (:host github :repo "tohammer/emrs-dirdiff" :files ("lisp/*.el")))
```

`doom sync` clones both repositories. The recipe follows `master`, so the
first emrs-dirdiff command after an update asks to build the module with
cargo (ADR [0004](docs/decisions/0004-module-comes-from-emrs-install-on-first-use.md)).
Update `emrs` together with `emrs-dirdiff`. This recipe has not been
tested.

### Manual installation

1. Clone this repository and emrs. For a prebuilt module, check out a
   release tag: the Elisp and the module must have the same version.
   v0.1.0 predates the installer; its own README describes how to install
   it.
2. Put `lisp/` and emrs's `elisp/` on `load-path` and
   `(require 'emrs-dirdiff)`. The installer gets the module on first use.

To place a module by hand instead, download the file for your platform
from the release, check it with `sha256sum --check --ignore-missing
SHA256SUMS` (macOS: `shasum -a 256 --check --ignore-missing SHA256SUMS`),
and put it on `load-path` as `emrs-dirdiff-module.so` (macOS: `.dylib`).

## Usage

Two commands start a comparison:

- `M-x emrs-dirdiff` asks for directory A, then for directory B. B
  defaults to the directory of the buffer in the other window.
- `M-x emrs-dirdiff-dired`, in a dired buffer, compares the two
  directories marked there. Without exactly two marked directories it
  compares the dired directory with the one shown by the dired buffer in
  the other window.

Both directories must be local, existing, different, and neither inside
the other; otherwise the command signals a `user-error`. The result buffer
is named `*dirdiff: A ↔ B*`, where A and B are the base names of the
directories. Running the command again for the same pair
reuses the buffer and compares again.

### The buffer

The buffer opens at once and fills while the module compares. The header
shows the counts per status, for example
`2 changed · 1 only in A · 1 only in B · 1 kind differs · 3 same (hidden)`.
While the comparison runs it shows the differences found so far, the
elapsed time and the stop key instead (there is no total, so no
percentage):

```
Comparing… 3 differences so far · 2 changed · 1 only in A · 4.2 s   C-c C-k to stop
```

The mode line shows the comparison method, whether ignore files apply and
the time the last comparison of everything took. Identical entries are not
listed unless `s` shows them. A root that cannot be read shows as an
error in the header. While no window shows the buffer it is not redrawn;
it catches up when it is shown again.

The tree view is the default. Each line has a status letter (`M` changed,
`A` only in A, `B` only in B, `T` kind differs, `!` error, `·` still
comparing, `?` incomplete), the name indented by depth, and on the right
the sizes and the line counts of changed text files. A `*` after the
letter marks the entry. Directories with differences are expanded to the
first three levels.

```
M    changed.txt            6 → 8         +2 −1
M  ▾ deep/                  1 changed
M    ▾ er/                  1 changed
M        n.txt              2 → 2         +1 −1
T    kindy                  kind differs (A: file)
A    only-a.txt             1
B    onlyb/                 2 files
```

The row of a directory on one side counts every file in it, also ignored
and hidden ones and those in `.git`, because copying or deleting it takes
them along. When a directory in it cannot be read, the row says so, and
the count is a lower bound: `at least 2 files (1 directory unreadable)`.

The section view (`v` toggles it, `emrs-dirdiff-default-view` sets the
first one) groups the same results into the sections Changed, Only in A,
Only in B, Kind differs, Errors and Same, each a flat list of relative
paths. Empty sections are left out and Same starts folded.

```
▾ Changed (2)
    changed.txt                 6 → 8         +2 −1
    deep/er/n.txt               2 → 2         +1 −1

▾ Only in A (1)
    only-a.txt                  1

▾ Only in B (1)
    onlyb/                      2 files

▾ Kind differs (1)
    kindy                       kind differs (A: file)

▸ Same (3)
```

### Keys

`?` opens a transient menu with every command below and the current
settings of the buffer.

| Key | Command | Action |
|---|---|---|
| **Open** | | |
| `RET` | `emrs-dirdiff-open` | On a changed file: a `diff-mode` buffer of the pair (`diff-no-select`, with `-w` when whitespace is ignored). On a file or directory present on one side: visit it. On a directory present on both sides, or a section header: fold or unfold |
| `e` | `emrs-dirdiff-ediff` | ediff of the pair |
| `o`, `O` | `emrs-dirdiff-visit-a`, `-visit-b` | Visit the entry on side A, on side B |
| `d` | `emrs-dirdiff-dired-entry` | dired at the entry's directory on the side that exists (A if both) |
| **Move** | | |
| `n`, `p` | `emrs-dirdiff-next-difference`, `-previous-difference` | Next, previous difference |
| `N`, `P` | `emrs-dirdiff-next-group`, `-previous-group` | Next, previous directory with differences (section header in the section view) |
| `TAB` | `emrs-dirdiff-toggle-fold` | Fold or unfold the directory or section at point |
| `S-TAB` | `emrs-dirdiff-toggle-fold-all` | Fold every directory (every section in the section view) when any is unfolded, else unfold them all |
| `^` | `emrs-dirdiff-up` | Go to the parent |
| **Show** | | |
| `s` | `emrs-dirdiff-toggle-same` | Show or hide identical entries (section view: unfold or fold the Same section) |
| `i` | `emrs-dirdiff-toggle-ignore-files` | Toggle whether `.gitignore` and similar files apply; compares again |
| `/` | `emrs-dirdiff-filter-name` | Filter by name (substring of the relative path; empty clears; case-insensitive unless it has an uppercase letter) |
| `f` | `emrs-dirdiff-cycle-status-filter` | Cycle the status filter: all, changed, only A, only B |
| `v` | `emrs-dirdiff-toggle-view` | Switch between tree and section view |
| **Act** | | |
| `m`, `u`, `U` | `emrs-dirdiff-mark`, `-unmark`, `-unmark-all` | Mark, unmark (both move down a line), unmark all |
| `>`, `<` | `emrs-dirdiff-copy-a-to-b`, `-copy-b-to-a` | Copy A → B, B → A |
| `D` | `emrs-dirdiff-delete` | Delete |
| `w` | `emrs-dirdiff-copy-path` | Copy the relative path; with a prefix argument, the absolute path on A (on B if the entry is not in A) |
| **Compare by** | | |
| `c`, `t` | `emrs-dirdiff-compare-content`, `-compare-size-time` | Compare by content, by size and time; compares again |
| `W` | `emrs-dirdiff-toggle-whitespace` | Toggle ignoring whitespace; compares again |
| **Comparison** | | |
| `g` | `emrs-dirdiff-rescan` | Compare again; with a prefix argument and point on a directory present on both sides, only that directory (refused while a comparison runs) |
| `x` | `emrs-dirdiff-swap` | Swap A and B; clears the marks |
| `C-c C-k` | `emrs-dirdiff-stop` | Stop the comparison and the rescans waiting behind it |
| `q` | `quit-window` | Quit the window; the buffer and its instance stay until the buffer is killed |

The buffer's settings (compare by, ignore files, whitespace, hidden
files, view) start from the options below and are then local to the
buffer. The menu shows their state. Keys not listed are those of
`special-mode`.

### Copy and delete

`>` and `<` copy and `D` deletes. They act on the marked entries, or on
the entry at point when nothing is marked, and only on what the
comparison showed:

- A filter (`/`, `f`) does not limit an action: a directory is copied or
  deleted with the entries in it that the filter hides, and marks on hidden
  rows count. The question then says how many of the entries are hidden:
  `Copy 3 entries A → B, 2 hidden by the filter`, or for a directory to be
  deleted `src (A; 12 in it hidden by the filter)`. Identical entries that
  do not pass the filter count too, whether or not `s` shows them.
- An entry below another marked entry is covered by it. Marks on paths
  the comparison does not know, and entries still being compared, are
  left out.
- Copying a file overwrites the other side's file. An entry present on
  one side only is copied whole into the other side, keeping times and mode
  bits; a symbolic link is copied as a link. Special files (FIFOs, sockets,
  devices) in a copied directory are left out, and the message names them.
- A copy is made under a temporary name beside the target and renamed into
  place when it is complete. If it fails or is stopped, the target stays as
  it was. Other hard links to an overwritten file keep their contents. A
  write-protected file is not overwritten.
- On Linux an overwritten file keeps its own `user.*` extended attributes;
  those of the source are not copied. So one that describes the old
  contents, such as a stored checksum, is then outdated, as after `cp`.
  When they cannot be kept, the file is copied all the same, and the
  message says for which entries and why. On macOS the attributes of an
  overwritten file are lost.
- Copying a directory present on both sides copies the differences listed
  below it, one entry at a time: changed files, entries only on the source
  side, kind differences. Nothing else in it is touched: ignored, hidden
  and identical files stay as they are, and so do entries only on the
  target side. To copy ignored or hidden files, compare with `i` (ignore
  files off) or with hidden files shown first.
- A kind difference (a file on one side, a directory or link on the
  other) is replaced: the source is copied, then the old target deleted. A
  target directory that cannot be deleted whole for lack of permissions is
  left alone.
- Deleting asks which side with `read-char-choice` (A, B or both), once,
  only when an entry is present on both sides; an entry present on one
  side is deleted there. Deleting a directory deletes everything in it,
  or nothing when permissions for a part of it or for its parent
  directory are missing; a directory in which something could not be
  compared is not deleted, because that may be the only copy.
- `D` deletes identical entries too, when they are shown (`s`) and at
  point or marked. The question names them: `Delete 4 entries (4 in A), 3
  identical`.
- Deletions, including those of a replacement, use `delete-file` and
  `delete-directory` with the trash argument, so
  `delete-by-moving-to-trash` decides whether entries go to the trash.
  If a move to a trash on another file system fails half way, the
  message names the trash, which has a full copy, and what is left.
- Entries that cannot be acted on (copying an entry that does not exist
  on the source side, an identical entry or a special file; an entry that
  could not be compared) are left out, and the question or a message
  says so.

Each action asks once for the whole set. The question lists the
operations (ten, then "and N more"), names the direction or the side,
and says separately how many existing files will be overwritten and how
many entries replaced, for example `Copy 4 entries A → B: 2 files
overwritten, 1 directory replaced (deleted)`. For a directory that is
deleted or replaced, it counts the files on disk and names those the
comparison did not show, for example `build (A; 3 files in it not in the
comparison)`: ignored and hidden files, those in `.git`, files added
since, and everything in the directory of a kind difference. The files
that the row of a directory on one side counts are known; those of them
that are ignored, hidden or in `.git` are named apart, as in `build (A;
2 ignored or hidden files in it)`. The question says "changed since the
comparison" when files that the comparison did show were edited, renamed
or removed since; `g` shows how. It is `yes-or-no-p` whenever anything
is overwritten, replaced or deleted, else `y-or-n-p`.

Before each operation the entry is checked on disk against the
comparison: the same kind on each side involved and, for files, links
and kind differences, the same size and modification time (to the
second), and for a symbolic link the same target. What is deleted must
also be as it was when the question was asked, with everything in it.
Every directory between the root and the entry must be a real directory,
not a symbolic link, so an operation never reaches outside the roots.
The roots must still be the directories of the last comparison of
everything. Before an entry present on one side is deleted, the other
side must be there without it. An entry that fails is skipped and
reported with the reason; `g` brings the view up to date.
Relative paths are appended to the roots as they are, so an entry named `~`
is not the home directory.

An unmounted disk can leave an empty directory in the place of a root, so
that everything looks one-sided. The buffer remembers which directory each
root was when the pair was opened. While the last comparison of everything
(`g`, an option that compares again, `x`) found another one, the header
and every question of copy and delete say so, for example `B is another
directory than when this comparison was opened (disk unmounted?)`; the
action stays allowed. The warning goes when a later comparison finds the
first directory again. A disk that is mounted again can get another device
number and then warns too. Opening the pair again with `emrs-dirdiff`
clears the warning and remembers the directories anew. A disk that was
already unmounted when the pair was opened is not noticed.

- Copy and delete run in Emacs and block it until they finish, which
  takes a while for large directories.
- An action stops at the first error and shows a warning with the path
  and how many operations were done. `C-g` stops it too and says how many
  were done. What was done stays done. A directory being deleted when the
  action stops may be deleted in part.
- Afterwards every path an operation ran on is compared again. A mark is
  cleared when every operation on its path succeeded. These rescans wait
  while another comparison is running, one at a time.

### Stopping and comparing again

`C-c C-k` stops the running comparison and drops the rescans waiting
behind it (`C-g` keeps its usual meaning). The header then reads
"Stopped after …" with what was found so far. Until every part has been
compared to the end, the header says "Incomplete", also when a later
comparison of one entry finishes; `g` compares everything. A stopped or
failed comparison of a single path keeps the results it was to replace.

A directory that was not compared to the end does not look identical or
finished: without a difference below it, its row has the letter `?` and
says "incomplete"; else its counts end in "so far". The tree shows such a
row also while identical entries are hidden. A name filter keeps it when
its path matches, a status filter hides it. A directory in which nothing
was found before the stop has no row; only the header tells of it. `D`
deletes an unfinished directory, and the question says that it was not
fully compared.

Killing the buffer, or changing its major mode, stops its comparison
too. `g` compares everything again; after an error such as a failed
module load it also starts a new instance. `c`, `t`, `W` and `i` change
a setting and compare again.

## Options

Each comparison buffer starts with the value of these options at the time
it was created.

| Option | Default | Meaning |
|---|---|---|
| `emrs-dirdiff-compare-by` | `content` | `content` compares file bytes; `size-time` compares size and modification time to the second and reads nothing |
| `emrs-dirdiff-respect-ignore-files` | `t` | `.gitignore`, `.ignore` and the global git excludes apply, each side under its own rules; `.git` directories are always skipped |
| `emrs-dirdiff-ignore-whitespace` | `nil` | Text files (no NUL byte in the first 8 KiB, at most 4 MiB) that differ only in whitespace count as identical |
| `emrs-dirdiff-show-hidden` | `t` | Names starting with a dot are compared |
| `emrs-dirdiff-default-view` | `tree` | The first view of a buffer: `tree` or `sections` |

Faces:

| Face | Inherits from | Used for |
|---|---|---|
| `emrs-dirdiff-changed` | `diff-changed` | Changed entries |
| `emrs-dirdiff-only-a` | `diff-removed` | Entries only in A |
| `emrs-dirdiff-only-b` | `diff-added` | Entries only in B |
| `emrs-dirdiff-error` | `error` | Entries that could not be compared, and error messages |
| `emrs-dirdiff-mark` | `bold`, `warning` | The `*` of a marked entry |
| `emrs-dirdiff-dim` | `shadow` | Details, identical entries, directories being compared |

## Performance

On a Linux machine with warm caches (tmpfs), two trees of 100,000 files
each with 1,000 changed files took 0.43 s to compare by content and 0.18 s
by size and time. `diff -rq` took 0.82 s on the same trees. These figures
come from the module run in Rust tests; the time Emacs spends handling
the items, and trees on a cold disk cache, were not measured. Setup and
commands are in [`docs/benchmark.md`](docs/benchmark.md).

## Limitations

- Remote (TRAMP) directories are not supported; use `ztree-diff` for them.
- File names that are not valid UTF-8 are converted lossily, so they may
  not name the real file.
- Copy and delete run in Emacs and block it for large trees.
- Copying a directory present on both sides copies only the differences
  the comparison listed; ignored and hidden files in it are never copied.
- An entry changed on disk after the comparison is skipped by copy and
  delete until `g` compares again.
- `.gitignore` files above the roots and `.git/info/exclude` are not
  applied. The global git excludes are matched relative to Emacs's current
  directory, so their anchored patterns can misfire.
- There is no three-way comparison.

## Development

`cargo fmt --all -- --check`, `cargo clippy --all-targets -- -D warnings`
and `cargo test` check the Rust side; `tests/run-ert.sh` builds the module
and runs the ERT suite in batch mode with the module assertions on, with a
temporary `emrs-install-directory` and downloads off. With
`EMRS_MODULE_FILE` set it tests that module file instead of building one,
and `EMRS_EL_DIR` names the directory of `emrs.el` (the release workflow
sets both).

To release version X.Y.Z: set it in `Cargo.toml` (`version`; run `cargo
build` so `Cargo.lock` follows), in `emrs-dirdiff-module-version` and in
the `;; Version:` header of `lisp/emrs-dirdiff.el` (a test checks that they
agree), merge, and push the tag `vX.Y.Z`; the release workflow builds,
tests and publishes the module files. Then set the three to the next
`-snapshot` version, for example `0.4.0-snapshot` (emrs ADR 0008): the
installer downloads only the release of the exact version and never for a
`-snapshot` one.

## Licence

Rust code: MIT OR Apache-2.0 (`LICENSE-MIT`, `LICENSE-APACHE`). Elisp code:
GPL-3.0-or-later (`LICENSE-GPL`).
