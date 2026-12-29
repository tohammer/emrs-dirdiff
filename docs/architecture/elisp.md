# Architecture: the Elisp side

Part of [the architecture](../architecture.md). The module is in
[`module.md`](module.md).

## Commands and instance

`emrs-dirdiff` and `emrs-dirdiff-dired` validate the pair
(`emrs-dirdiff--check-dirs`: local, existing, distinct, not nested;
`user-error` otherwise) and call `emrs-dirdiff--open`, which reuses the
buffer comparing the same true names or makes `*dirdiff: A ↔ B*` in
`emrs-dirdiff-mode`, copies the defcustoms into buffer-local settings and
starts a comparison. Each buffer owns one instance, started on demand by
`emrs-dirdiff--ensure-instance` (a load error or a failed instance is kept
in `emrs-dirdiff--instance-error`, shown in the header, and the next `g`
starts a new instance) and stopped, with its stream and timers, from
`kill-buffer-hook` and `change-major-mode-hook` (`emrs-dirdiff--kill`).

Loading (`emrs-dirdiff--load-module`) is `emrs-install-load` of emrs's
`emrs-install.el`. The module is registered at load time with
`emrs-dirdiff-module-version`, the release URL and this file as `:source`
(ADR 0004). The installer finds the installed version under
`emrs-install-directory`, else `emrs-dirdiff-module` on `load-path`, else
downloads the release file (not for `-snapshot` versions) or offers a
cargo build in the checkout; it also offers a rebuild of a local build
older than its sources and warns when the module reports another version.

The other commands (keys in the spec; functions are `emrs-dirdiff-*`):
`open` (RET: a diff-mode buffer from `diff-no-select`, with `-w` when
whitespace is ignored; visit a one-sided entry; fold a directory or
section), `ediff`, `visit-a`/`visit-b`, `dired-entry`, `copy-path`,
movement (`next-difference` over lines whose status is a difference,
`next-group` over directories with differences below them or section
headers), filters, `toggle-view` and the settings toggles, which change
the buffer-local setting and start a full comparison. `swap` stops the
instance, exchanges `--a` and `--b`, renames the buffer and compares with
a new instance; folds and view stay, marks are cleared (a mark went with a
direction).

## Stream handling

`emrs-dirdiff--compare` cancels the buffer's own running stream with
`emrs-cancel` (after forgetting it, so its `cancelled` end is ignored),
clears the model (or, for a subtree, drops the entries at and below it) and
opens `emrs-call-stream` with `:compare`. Callbacks act only while their
call is still `emrs-dirdiff--stream`. `:on-batch` adds each item to the
model and schedules a redraw; `:on-end` records `done`, `stopped`
(`cancelled`, or `failed` with the message `cancelled`) or `failed`. Only
a comparison of everything sets the summary and the elapsed time; a
subtree rescan keeps those of the last full comparison, and the header
says "Comparing PATH…" while it runs.

`--incomplete` holds the paths whose comparison has not finished, `""` for
all. `emrs-dirdiff--compare` and `emrs-dirdiff--rescan-paths` add a path,
only an end `done` of it or of a directory above it takes it out, so a
stop, a failure and a dropped queue leave it there. The state `done`
belongs to the last stream alone: while a path remains, the header and the
mode line say "incomplete" and no marks are pruned.

`rescan` with a prefix argument is refused while a stream runs, since it
would cancel that comparison part way (ADR 0003); plain `g` cancels and
starts over.

## Model

Buffer-local hash tables keyed by relative path:

- `--items`: the difference items.
- `--done`: the finished directories with their `:same` counts.
- `--children`: each directory's known children, filled for every item and
  `done` path and their ancestors, so directories without items of their
  own exist as ancestors.
- `--counts`: per directory, the differences below it by status, updated
  for all ancestors on each item.
- `--same`: the cached `:same` replies, fetched once per comparison for
  each expanded finished directory while `s` is on.
- `--folds`: the user's fold state per path, kept across redraws and
  comparisons.

A directory's displayed status comes from these: its own item, else
changed when anything below differs, else same when `done`, else comparing
while running and incomplete after that. `emrs-dirdiff--unfinished-p` (a
directory on both sides without `done`) also marks the delete operations
whose question says "not fully compared".

A subtree rescan rebuilds `--children` and `--counts` from the remaining
items, `done` directories and unfinished directories
(`--unfinished-dirs`: one with every difference below it resolved is
known from `--children` alone), keeps the rescanned path among its
parent's children only when it is a directory present on both sides, and
adjusts the ancestors' `done` counts by the difference of the subtree's
new and old `:same`; a single file counts 1 while it is identical, which
the disk tells after a rescan that brought no item (`--rescan`). The
results it replaces wait in `--replaced`; `emrs-dirdiff--model-restore`
puts them back when it is stopped or fails.
After `emrs-cancel`, `--on-end` also sends `(:cancel)`: the module then has
its identical entries back before it answers the next `:same`.
When it ends `done`, `emrs-dirdiff--rescan-ended` removes a path
that came back with nothing from its parent's children, clears `--rescan`
and forgets the parent's cached `:same` reply.

## Views and redraw

`emrs-dirdiff--schedule-redraw` sets one timer at most
`emrs-dirdiff--redraw-interval` (0.2 s) after the last redraw; a 1 s
ticker refreshes the elapsed time while running; the end of a stream
redraws in a timer slot of its own. `emrs-dirdiff--redraw` records point
and every window's point and start as (path, line, column) from the
`emrs-dirdiff-path` property every line carries, erases the buffer,
inserts the header and the body from the renderer of `emrs-dirdiff--view`
(`emrs-dirdiff--renderers`), which fills `--line-index` (path to line
start), and puts point back on the same path, else on the next entry of
the same directory (else the previous one), else on its nearest visible
ancestor; in the section view on the same line number. When the path is missing (after `g` cleared the model), the
wanted position is kept and tried again on later redraws while point has
not moved. The timer-driven redraws skip a buffer no window shows and set
`--dirty`; `emrs-dirdiff--on-shown`, in `window-buffer-change-functions`,
redraws it when a window shows it again.

Root warning: a comparison of everything records the file identifier of
each root in `--root-ids`, and in `--opened-ids` for a side that has none
there. `emrs-dirdiff--root-warning` names the sides where both are known
and differ; the header shows it on a line of its own and
`emrs-dirdiff--warned` puts it before the question of a copy or delete.
`emrs-dirdiff--open` empties `--opened-ids` when it reuses a buffer, and
`swap` exchanges its sides.

Header errors: an instance error, a failed comparison, or an `error` item
for the root replace the counts with the message and the key to restart.

The section view (`emrs-dirdiff--render-sections`) lists the sections
Changed, Only in A, Only in B, Kind differs, Errors and Same, each a flat
list sorted by path with the tree's right-hand columns; empty sections are
omitted. It reads `--items` directly, so it fills as items arrive. A
header line carries the path `""` and the property `emrs-dirdiff-section`;
`--line-index` maps section symbols to their header, and the position key
of a redraw is (PATH LINE COLUMN SECTION), so point on a header survives a
redraw. Same is folded unless opened; unfolding it fetches `:same` for
every finished directory. `v` switches the view and moves to the nearest
entry line when the new view does not show the path at point.

Filters: `--name-filter` (a substring of the relative path, smart-case:
the redraw binds `case-fold-search` from `--name-fold`) and
`--status-filter`. `emrs-dirdiff--match-p` tests one entry. The section
view applies it per row; the tree view gets `--keep` for the duration of a
redraw, the matching entries and their ancestors, and
`emrs-dirdiff--children-of` drops everything else. The counts stay totals.

## Marks and actions

Marks (`emrs-dirdiff--marks`) are kept by path, so they survive redraws
and view toggles. Both renderers show a `*` (face `emrs-dirdiff-mark`) in
place of a space, so no alignment changes. When a comparison ends `done`
with no rescan queued, `emrs-dirdiff--prune-marks` drops the marks of
paths the model no longer knows.

Actions (`>` `<` `D`) act only on what the comparison showed (ADR 0002).
`emrs-dirdiff--targets` returns the marked entries, else the entry at
point, leaving out entries below another target and refusing unknown paths
and entries still `comparing`. The action is planned from the model as a
list of operations on single entries: `emrs-dirdiff--plan-copy` turns a
one-sided entry into `new`, a changed file into `overwrite`, a changed link
into `relink`, a kind difference into `replace`, and a directory present on
both sides into the operations for the differences listed below it, walking
`--children`. Identical entries, target-only entries, `error` entries and
special files are left out with a reason. `emrs-dirdiff--plan-delete` makes
one `delete` per side, asking which side when an entry is on both, also for
identical entries (`:identical`), which the question names. Filters do not
change the plan; `:hidden` of an operation lists the entries it takes along
that do not pass `emrs-dirdiff--match-p`, for the question. For a directory
on both sides `emrs-dirdiff--hidden-below` collects them from the model and
`:same` with `:below t`. One question covers the action and names every
kind of operation separately; `yes-or-no-p` when anything is overwritten,
replaced or deleted.

Paths are joined to the roots by concatenation (`emrs-dirdiff--file`),
never `expand-file-name`, which turns a top-level `~` into the home
directory. Before each operation `emrs-dirdiff--op-problem` checks the
entry on disk with `file-attributes` (which does not follow links)
against the item (size, time to the second and, for a link, the
`:target` of its side; see `emrs-dirdiff--target-matches-p`),
`emrs-dirdiff--parents` that every directory down to the entry is a real
one, and `emrs-dirdiff--root-there-p` that the roots have the file
identifiers recorded when the last full comparison started
(`--root-ids`). For the deletion of a one-sided entry it checks the
other side too: the root is there and the entry absent. An entry that
fails is skipped and reported with the reason.

A `delete` and a `replace` carry `:seen`, what they delete as it is on disk
when the question is asked (`emrs-dirdiff--seen`; for a directory a survey
of everything in it), and `:unshown`, what of it the comparison did not
show. A directory on both sides is compared by name with the items and the
identical entries (one `:same` with `:below t`). Of a one-sided directory
only the number of files is known, so files gone could hide new ones; its
`:digest` is compared with one that the module makes now (request
`:digest`); without an answer it counts as changed. Names that are not
UTF-8 are matched by what the module makes of them (`emrs-dirdiff--lossy`),
each item for one file only. The question names the unknown files and says
"changed since the comparison". It also names the `:skipped` files of a
one-sided directory, which the row counts but does not tell apart. When the
operation runs, `:seen` must still hold.
`emrs-dirdiff--delete-refusal` refuses to delete
an `error` entry and a directory with one below it; a directory read in
part is told from one not read at all by its `done` item
(`emrs-dirdiff--partial-dir-p`). Every
deletion passes the TRASH argument, so `delete-by-moving-to-trash`
applies. `emrs-dirdiff--perform` runs the operations in order; on the
first error, or a quit, it stops and reports "N of M done", queues the
rescan of every target an operation ran on and clears the mark of a target
only when all its operations were done.

`emrs-dirdiff--op-copy` makes every copy under a name from
`emrs-dirdiff--temporary-name` in the target's directory, checks the
operation again and renames the copy into place (ADR 0005). Before the
check, for an `overwrite` on GNU/Linux, `emrs-dirdiff--keep-attributes`
has the module give the copy the `user.*` attributes of the target
(request `:keep-attributes`, names encoded as on disk). It waits for the
answer, so `C-g` ends it like the copy. A failure does not stop the
action: the reason goes into the operation's `:unkept`, which the report
lists by reason (`emrs-dirdiff--unkept-text`), and the mode of the copy
is put back should the module still have it writable. After a timeout or
an unknown request the module is not asked again during the action
(`emrs-dirdiff--gave-up`).
`emrs-dirdiff--copy-directory` copies entry by entry: `copy-directory` stops
at a special file and takes the modes of new files from the umask.
`emrs-dirdiff--perform` binds `inhibit-quit`; only the copying and deletions
of their own bind it back to nil, so a quit cannot split the last step from
its count. `emrs-dirdiff--put-in-place` swaps the entries of a `replace`:
the old one is moved aside first and moved back when a later step fails.
`emrs-dirdiff--discard` removes the copy after an error or a quit, without
the trash. `emrs-dirdiff--check-deletable` refuses a directory that cannot
be emptied, or not be removed from its parent, before anything in it is
deleted; with the trash on only where `emrs-dirdiff--deleted-piecewise-p`
says that Emacs would copy and delete (ADR 0005). A move to the trash that
ends half way signals `emrs-dirdiff-partly-deleted`, which names the trash
and what is left.

## Rescan queue

Rescans after an action go through `emrs-dirdiff--rescan-queue`, because
the instance runs one `:compare` at a time (ADR 0003).
`emrs-dirdiff--rescan-paths` queues the paths (a path covered by a queued
ancestor is dropped; a queued descendant is replaced) and forgets the
cached identical entries of their parents. A queued path starts when no
stream is running; `emrs-dirdiff--on-end` starts the next one when a
stream ends `done` or `failed`. A stopped stream, and a full
`emrs-dirdiff--compare ""`, clear the queue. Actions are not refused while
the whole tree is compared; their rescans wait for it.

## Menu

`emrs-dirdiff.el` autoloads `emrs-dirdiff-menu` (`?`). Every key of the
spec's Keys table is a suffix that runs the command the mode binds to the
same key. Toggles use `:description` functions that read the buffer-local
settings of the comparison buffer the menu was opened from
(`transient--original-buffer`); the Act group heading says whether the
marks or the entry at point will be used. The settings, marks and
movement commands carry `:transient t`, so the menu stays open and shows
the new state.
