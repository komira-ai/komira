# =============================================================================
# tar — a tar reader and writer over bytes in memory.
# =============================================================================
#
#   * `write_entry(out, header, data, format)` appends one entry to an
#     archive's bytes: a `TarHeader` (path, kind, mode, link target, owner,
#     time) and its data, in `TarFormat.GNU` (GNU long-name records for a
#     path or a target over 100 bytes) or `TarFormat.USTAR` (the POSIX
#     `prefix` field). `write_end(out)` appends the two zero blocks that end
#     an archive (write.mojo).
#   * `pack_reproducible(entries)` packs a list of `TreeEntry` (directories,
#     files, symlinks) into a whole archive whose bytes depend only on the
#     paths, kinds, data, execute bits and targets: sorted by path, owner
#     0:0, time 0, fixed modes. Its bytes are those of jobscheduler's Rust
#     bundle packer for the same tree (reproducible.mojo).
#   * `TarReader(archive)` gives the entries of an archive one at a time
#     (`next`), each a `TarEntry`: its `TarKind`, path, link target, mode,
#     size and where its data is (`data`). It applies GNU long-name records
#     and the ustar prefix, and no rule of its own: a `..` path or a link
#     that leaves the tree is the caller's to refuse (read.mojo).
#   * `TarError`, `TarErrorKind`: what every failing call raises: a broken
#     archive (with the byte offset of its header) or an entry a header
#     cannot hold (error.mojo).
#
# No file system, clock or environment: the caller reads and writes the
# bytes.
#
# Deps: none beyond the standard library.
# =============================================================================

from tar.error import TarError, TarErrorKind
from tar.kind import TarKind
from tar.read import MAX_RECORD_BYTES, TarEntry, TarReader
from tar.reproducible import TreeEntry, pack_reproducible
from tar.write import TarFormat, TarHeader, write_end, write_entry
