# Backlog

Open points only. Delete an item when it is done; git keeps the history.
Deferred review findings name their origin, the reason and when to
revisit.

These were left out of version 1 by the spec
([`specs/2026-10-14-emrs-dirdiff-v1.md`](specs/2026-10-14-emrs-dirdiff-v1.md),
section Scope). Revisit after version 1 ships.

## Remote directories (TRAMP)

Compare directories on remote hosts. Version 1 signals a `user-error`
that points to `ztree-diff`.

## Copy and delete in the module, with progress

Version 1 copies and deletes in Elisp, which blocks Emacs for large
directories.

## Three-way comparison and merging

Compare three trees and merge differences.

## Plain directory tree browser

The `ztree-dir` half of ztree.

## Save and reopen a comparison

Keep a comparison's results across sessions.

## Compare archives as directories

Treat zip and tar archives as directory trees.

## Prebuilt module binaries on Windows

`.github/workflows/release.yml` (emrs's reusable release workflow) builds
and tests the module for linux-x86_64, linux-aarch64 and macos-aarch64 and
runs the ERT suite against each file. Windows is left out of `platforms`
because it is untested (README, Status).

## Large results: show more

If more than 100,000 differences prove slow to show, list the first 10,000
lines of a section with a "show more" line. Origin: spec section "Error
handling". Revisit when measured slow.

## Deferred findings of the version 1 review (2026-10-14)

Origin: the review of the version 1 branch against
[`specs/2026-10-14-emrs-dirdiff-v1.md`](specs/2026-10-14-emrs-dirdiff-v1.md).
Deferred because each is rare in practice or needs a design decision; the
clear defects of that review were fixed.

### File names that are not valid UTF-8

`session.rs` converts names with `to_string_lossy`. Such a name comes back
from Lisp with U+FFFD, so a rescan or `:same` lookup misses it, and two
different names can map to one path. Needs a lossless encoding (bytes or
an escape) in the protocol. Revisit on a report, or before claiming
support for arbitrary file names.

### Ignore rules beyond the root

`.gitignore` files above the roots and `.git/info/exclude` are not
applied, and the global excludes are matched relative to Emacs's current
directory, so their anchored patterns can misfire (spec section
"Comparing" states what is applied). Revisit if comparisons of
subdirectories of a repository show entries git ignores.

### Section view fetches identical entries per directory

Unfolding the Same section sends one `:same` request per finished
directory at once; on a tree with many thousands of directories that is
many thousands of calls. A single request returning all identical entries
(or a paged one) would do. Revisit when the section view is used on large
trees.

### Rescanning an entry in a huge parent directory

A rescan of one entry lists its whole parent directory, and that listing
cannot be interrupted. Revisit if rescans after actions feel slow in
directories with very many entries.

### "Same" counts after a single-path rescan

A rescan of one entry does not update the identical-file counts of its
ancestors; `g` recomputes them. Revisit together with any change to how
rescans report counts.

## Review of 2026-12-26: actions on files

Origin: full review of emrs, quarry and emrs-dirdiff, 2026-12-26, at commit
19bd4cb (line numbers are of that commit). Not fixed yet; "run" means
reproduced, "read" means found by reading only. The three high ones here and
in the next section can cost files; do them first.

- **High: `replace` deletes the target before the copy succeeds**
  (`lisp/emrs-dirdiff.el:1776-1778`; run). For a kind difference with an
  unreadable source, the target directory is gone and the message says "0 of
  1 done". A full disk, a FIFO in the tree or `C-g` take the same path
  (read). Recoverable only with `delete-by-moving-to-trash`. Fix: copy to a
  temporary name in the target's parent, then delete the old target and
  rename. No test covers a failing `replace`.
- **Medium: overwriting writes into the existing file** (`:1774`; run). A
  target hard-linked to a file outside the roots changes there too (`rsync
  --link-dest`, `cp -al`), against the README's "never reaches outside the
  roots"; a copy that is interrupted leaves a truncated target. Fix: a
  temporary in the same directory and `rename-file`, shared with the item
  above.
- **Medium: deleting a directory checks only that it is still a directory**
  (`:1696`, `:2021-2048`; run). Ignored files, `.git` and files added since
  the comparison go too, while the row can say "0 files"; `replace` has the
  same gap, and for a kind difference any other kind passes (`:1689`). Fix:
  count what is on disk before the question, name what the comparison did
  not show, and check again before running.
- **Medium, to decide: `D` deletes identical entries** (`:2004-2019`; run),
  although spec and README leave them out of actions. Recommended: allow it,
  name "N identical" in the question and correct both texts;
  `emrs-dirdiff-test-tilde-names` relies on it.
- **Medium, to decide: actions on a directory ignore the active filter**
  (`:1911-1916`; run); marks on hidden rows act too (read). Recommended:
  only visible entries; else say "N hidden by the filter" in the question.
- **Low: after an action point jumps to the parent directory**
  (`:1026-1031`; run), so pressing the key again plans the whole directory.
  Fix: go to the next sibling.
- **Low: a link retargeted since the comparison is overwritten** without
  "changed since" (`:1696`; run). Fix: send the targets in the item.
- **Low: one FIFO or socket in a one-sided directory stops the whole
  action** (`:1760`; run), with a half-copied directory left; files in a
  copied directory also lose mode bits to the umask. Fix: copy entry by
  entry, skip and report special files.
- **Missing tests:** `delete-by-moving-to-trash` at t, hard-linked targets,
  ignored or added files in a deleted directory, actions under a filter.

## Review of 2026-12-26: comparison results

Origin, commit and evidence marks as in the section above.

- **High: a rescan reports an unreachable side as absent**
  (`src/walk.rs:340-349`, `src/session.rs:564`; run). When a root is gone
  (unmounted disk) or a parent directory cannot be read, `C-u g` on an entry
  gives `only-b` without a message, while a full comparison gives an error.
  `D` then deletes the remaining copy after its usual question;
  `emrs-dirdiff--op-problem` looks only at the side being deleted (read).
  Fix: `rules_along` tells "not a directory or not found" from any other
  error and from a root that is no directory; those become `error` items.
  Before deleting a one-sided entry, also check that the other root exists.
- **High: after a stopped comparison a later rescan makes the header claim a
  complete result** (`lisp/emrs-dirdiff.el:1180-1200`, `:382`, `:962-966`;
  run). `--on-end` sets `done` for any path, so after copying one entry it
  said "No differences" where `g` found 60. A stopped or (read) failed
  rescan also drops the entries below its path. Fix: keep the incomplete
  paths apart from the stream state, show "incomplete, press g" while any
  remain, and keep the old items until a rescan ends `done`.
- **Medium: a listing that breaks off reports the rest as one-sided**
  (`src/session.rs:392-403`, `src/walk.rs:252-269`; run with a failing
  `readdir`). The directory's row shows the error, its entries look like
  "Only in B". `begin_entry` handles this correctly. Fix: no one-sided
  verdicts for entries absent on a side that was read in part.
- **Low, to decide: `:files` of a one-sided directory is too low**
  (`src/walk.rs:360-379`; run). It leaves out ignored, `.git`, hidden and
  unreadable files, which actions take along. Recommended: count everything
  and report unreadable subdirectories; else change the spec text.
- **Missing tests:** header and model after a stop and a later rescan; a
  real partial listing.

## Extensions weighed on 2026-12-26

Origin: comparison with ztree, ediff-directories, Beyond Compare, Meld,
WinMerge and `rsync --dry-run` during the review of 2026-12-26. Ranked by
value for daily use. Pick when a need shows up.

- **Exclude patterns for a comparison,** such as `build/` or `*.pyc` where
  no ignore file names them. Today only ignore files and hidden names. Open:
  per session or an option, include globs, what copy and delete do with
  excluded files in a one-sided directory.
- **`next-error` over the differences:** `M-g n` in a diff buffer shows the
  next changed pair. Open: diff or ediff, one window, folded entries.
- **Show which side is newer, and act on it,** as `rsync --update`. `:mtime`
  already arrives. Open: a filter value or a mark command, clock skew, equal
  times. Also name it in the question when the target is the newer one.
- **Mark in bulk:** all that is shown under the filters, a region, a
  section. Open: a directory mark must not include hidden entries (see the
  filter item above).
- **Export the differences** as a list or a patch. Not the same as "Save and
  reopen a comparison". Open: text report or `diff -ru`, filtered or all.
- **Detect renames and moves, and ediff two chosen one-sided files.** Today
  a move shows as one entry on each side. Open: identical content only or
  similar, the cost of hashing.
- **Bookmarks and recent comparisons** for pairs that come back. Extends
  "Save and reopen a comparison" (only the pair and the settings). Open: the
  filters too.
- **Mouse and context menu.** Open: what a click does on a changed file.
- **Compare an entry again after ediff or a save of its file.**
- **Warn about modified buffers that visit affected files;** today the
  version on disk is copied without a word.
- **Grep the differing files with quarry,** as an optional dependency; needs
  quarry's search over a set of files first.
