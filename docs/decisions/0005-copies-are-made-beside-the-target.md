# 0005 — Copies are made beside the target, then renamed into place

Date: 2026-12-26
Status: accepted

## Context

Version 1 overwrote a file by writing into it, and replaced a kind
difference by deleting the target before copying. The review of 2026-12-26
showed what that costs: when the source could not be read, or the copy was
interrupted or ran out of space, the target was gone or truncated; and a
target hard-linked to a file outside the roots changed there too (`cp -al`,
`rsync --link-dest`).

## Decision

Every copy is made under a temporary name (`.emrs-dirdiff-XXXXXX`) in the
target's directory and renamed into place when it is complete. A kind
difference is replaced in this order: copy, move the old target aside,
rename the copy, delete what was moved aside or move it to the trash. If
the copy cannot be renamed, or the trash does not take the old target, the
old target is moved back. With the trash it is moved aside under its own
name, into a temporary directory of its own, so that the trash shows the
right name. (At first it went to the trash before the copy was renamed; a
failed rename then left no target.) A quit stops
the copying, not the last step. Both sides are checked again before the
last step, and a target directory that cannot be deleted whole for lack of
permissions is refused before the copy. That holds with the trash on too
when Emacs would copy the directory there and delete it piece by piece (the
trash is on another device, or has a directory of that name): such a move
can fail half way. Where the directory is renamed into the trash it is not
checked, because a rename moves all or nothing and needs no permissions
inside; checking always would refuse what the trash can take.

## Consequences

- An entry that fails leaves its target as it was, and no unfinished copy
  behind. The exception is a target whose deletion fails for another reason
  than permissions: the new entry is in place, and the error names the
  file that holds the rest of the old one and, if one is used, the trash,
  which has a full copy.
- Overwriting needs write permission on the target's directory, and space
  for the old and the new file at the same time. A write-protected file is
  still refused.
- The new file is another inode: other hard links keep the old contents,
  extended attributes of the old file are lost, except as amended below.
  Mode bits and time come from the source, as before. Owner and group are
  those of the old file where the system allows it.
- Amended 2026-12-29: on Linux, a file that overwrites a file gets the
  `user.*` attributes of the old one, not those of the source. The module
  sets them on the finished copy before the rename, so the new file never
  appears without them; a read-only copy is made writable (mode 0600) for
  that moment. Where they cannot be kept, the copy goes through and the
  report names the entry and why. The price: an attribute that describes
  the old contents, such as a stored checksum, is then outdated, as after
  plain `cp`. Other extended attributes are still lost, and on macOS all.
- A comparison running at the same time can see the temporary name.
- The trash records the temporary directory as the place a replaced target
  came from, so "restore" in a file manager does not put it back at its
  old place.
