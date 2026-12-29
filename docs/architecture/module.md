# Architecture: the Rust module

Part of [the architecture](../architecture.md). The Elisp side is in
[`elisp.md`](elisp.md).

## Service

`DirdiffService::handle` runs on the instance's emrs worker. The start
checks both roots and builds the instance's rayon pool (one thread per
CPU); stop drops it, and its threads end once the stopped comparison's
tasks have returned. `:compare` sets the stop flag of the previous
comparison, takes the stored results at and below the requested path out,
opens the stream (capacity 256) and hands it, with the pool, to
`session::run` on an emrs pool thread, then returns. `:same` answers from
the store; `:cancel` and instance stop set the running comparison's stop
flag. Request paths go through `session::parse_rel`, which refuses `..`,
absolute paths and other components that leave the roots.

`:keep-attributes` (`attrs::keep`, Linux only) runs on an emrs pool
thread. It reads the `user.` attributes of the old file and sets them on
the copy through one open file, not by name: a read-only copy needs mode
0600 meanwhile, and the old mode is put back also if Elisp gave up and
renamed the file. A read-only set-group-ID copy is left as it is, since a
`chmod` could drop the bit; that is reported as a failure.

## Session

`run` submits the first task to the pool (for a single entry, listing its
parent runs as a task too) and becomes the stream's only writer. Tasks
send items through a bounded channel (256); `run` forwards them with
`try_send`, waiting while Emacs has not drained the stream. Each instance
has its own pool, so tasks blocked on a full stream hold up only their own
comparison.

A directory task lists one level of both sides (`walk::list_level`),
decides one-sided, kind-differing, link and special entries at once, and
submits a task per file pair, per subdirectory and per one-sided directory
to count. Each directory present on both sides is a `DirNode` with a
counter of outstanding work and a link to its parent; the task that
finishes the last unit emits `done` and completes the parent in turn, so
no barrier is needed. Completing the root sends the summary and ends the
stream.

The side of an item (`session::Side`: size, modification time and, for a
link, its target as `Option<Box<str>>`, so a file costs no allocation) is
what Elisp checks the entry against before an action.

Identical entries are not sent but stored per directory (`Store`) under a
mutex. The store write is checked against the stop flag under the lock, so
a stopped comparison cannot write into a store cleared for its successor.
A rescan keeps the entries it replaces (`Store::begin`) until it has
finished (`commit`); stopped or failed, it puts them back (`rollback`), as
Elisp does with its model. Whoever sets the stop flag first settles the
store: the service when it stops a comparison, `session::settle` at the end
of one. A comparison of everything keeps nothing.

`Item` carries `kind` and `status` as strings because emrs encodes enum
values as one-element lists (spec "The service").

## Walk

`walk::list_level` lists one directory level of both sides, applies
`.gitignore`, `.ignore` and the global excludes per side (`Rules`, an `Arc`
chain) and pairs entries by name. Special files are told apart
(`Kind::Other(Special)`: fifo, socket, block or character device, through
`std::os::unix::fs::FileTypeExt`; one unknown kind elsewhere). Two of the
same kind are the same, different kinds have status `kind`; Lisp sees
`:kind "other"` for all of them. One walk, `contents`, looks at a one-sided
directory. It counts all files, also those that comparisons skip, because
actions take them along (`:files`), how many of these are skipped
(`:skipped`) and the directories that cannot be read whole (`:unreadable`).
It also makes a digest of the names, kinds, sizes, modification times and
link targets (`:digest`); the request `:digest` repeats it when Elisp asks
before a deletion. The digest leaves out permissions, link counts and the
times of directories, which change without a change of the contents (a
`chmod`, another hard link removed, an Emacs lock file that came and went);
the newest ctime would report all of these. The price: an edit that keeps
the size and the modification time is not noticed. `find_lossy` finds the
file for a path with U+FFFD in it, if only one fits.

A rescan of a single entry (`:compare :path "x/y"`) walks the parent path
from each root with `symlink_metadata` (`walk::rules_along`). The result is
a `Parent`: `Real` (listed), `Absent` or `Unknown`. A side where a
component is missing or is no real directory (a symbolic link, a file) is
not read at all, so the entry counts as absent there and its ignore rules
stop at the last real directory. Nothing outside the roots is read through
a symbolic link. Any other error on the way (permission denied, I/O), and
a root that is gone or no longer a directory, make the side `Unknown`: the
entry becomes an `error` item, see "Listing errors".

## Compare

`compare_files` compares by content (64 KiB blocks) or by size and time
(nothing read, no line counts). With whitespace ignored, a pair that
differs by bytes is compared again as text without whitespace. Text is
read through `take(4 MiB + 1)`, so a file that grew since the listing is
never read whole.

Line counts are made with `:by content` only, for text files of at most
4 MiB (checked on the listed sizes, then again while reading). The Myers
diff runs with a deadline of 0.5 s (`capture_diff_slices_deadline`); when
the deadline has passed after the call, the pair gets no `:lines`. The
diff cannot be interrupted, so the budget also bounds the cancellation
latency of a file task.

## Listing errors

An entry counts as absent on a side only when that side's directory was
listed to the end without it, or is really not there. `only-a` and
`only-b` let the user delete the remaining copy, so everything else is an
`error`; full comparisons and rescans share the code that decides it
(`walk::list_level_in`, `session::pair_task`).

- A side whose directory cannot be listed at all, or whose listing fails
  before its first entry, makes the directory one `error` item
  (`:kind "dir"`) and no `done`.
- When a listing breaks off later (`read_dir` yields an error and then
  ends), the directory gets one `error` item with the message `some
  entries could not be read: …` (the first such error) and still its
  `done`; Elisp keeps `done` apart from the items, so both show. Entries
  read on both sides are compared as usual. An entry that the broken
  listing did not yield but the other side has is `EntrySide::Unreadable`
  and gets an `error` item of its own, `cannot tell whether it is in A: …`,
  with the metadata of the side that has it and its `:kind`, unless that
  is a directory: Elisp takes an `error` of `:kind "dir"` for a directory
  on both sides, which it expands and acts on once anything below it is
  known. An entry that only the broken side could have is not reported.
- A rescan of a single entry gives the same `error` item when its parent
  is `Unknown`, cannot be listed or is listed in part without the entry.
  If the other side does not have the entry either, the item has only
  `:path`, `:status` and `:message`.

Tests make a listing break off with an entry named `walk::TEST_BREAK`,
which yields what `read_dir` does then: some entries, one error, the end.

A task that panics sends one `error` item for its path ("internal error in
emrs-dirdiff"; `:kind "dir"` for a listing, `"file"` for a file pair) and
completes its parent; a directory whose listing panicked gets no `done`.
The panic is caught with `catch_unwind`, hence `panic = "unwind"` in the
profiles.

## Cancellation

The call's `CancelToken` (cancelled by `emrs-cancel` and by instance stop)
and the service's stop flag (`:cancel`, a newer `:compare`, `stop`) are
checked by every task before it starts, by `compare_files` between blocks
and before the line diff, and by `run` every 5 ms; `run` then drops the
channel, which releases tasks blocked on it. A comparison stopped by the
flag ends its stream `failed` with the message `cancelled`, because emrs
gives a module no way to end a stream `cancelled`.
