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

## Review of 2026-12-26: open points

Origin: full review of emrs, quarry and emrs-dirdiff, 2026-12-26. Its other
findings are fixed on the branch `fix/review-2026-12-26`; these wait for a
decision or were found while fixing.

- **To decide: `D` deletes identical entries,** although spec and README
  leave them out of actions. Recommended: allow it, name "N identical" in
  the question and correct both texts; `emrs-dirdiff-test-tilde-names`
  relies on it.
- **To decide: actions on a directory ignore the active filter;** marks on
  hidden rows act too. Recommended: only visible entries; else say "N
  hidden by the filter" in the question.
- **To decide: `:files` of a one-sided directory is too low**
  (`count_files` in `src/walk.rs`). It leaves out ignored, `.git`, hidden
  and unreadable files, which actions take along; the question of an
  action counts them since the fix, the row does not. Recommended: count
  everything and report unreadable subdirectories; else change the spec
  text.
- **An unmounted disk that leaves an empty mount point** looks like an
  empty root to a full comparison, so everything is one-sided. Actions
  compare the root's inode and device with those of the last full
  comparison, so only a full comparison after the unmount is affected.
  Option: remember the root when the session starts and say in the header
  that it is another directory now.
- **After a stop, a directory that was not reached counts as "same"** in
  its row; only the header says that the result is incomplete.
- **A link retargeted within the same second to a target of equal length**
  is not noticed before an action. Option: send the targets in the item.
- **Overwriting loses `user.*` extended attributes** of the target, and its
  owner where the system does not allow keeping it (ADR 0005).
- **`actions/checkout` in `ci.yml` is not pinned to a commit.**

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
