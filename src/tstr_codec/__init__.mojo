# =============================================================================
# tstr_codec — the TSTR folder record of a tree: encode, decode and digest of
#   one directory, byte for byte the format of komira-ai/tierstore.
# =============================================================================
#
#   * `FolderRecord`: a directory's mode and its children, strictly sorted by
#     name; `encode()` is its one canonical byte form, `digest()` the SHA-256 of
#     those bytes (the root's digest names the tree), and `decode(bytes)` reads
#     a record and refuses every other form (record.mojo).
#   * `FolderChild`: a file (mode, size, SHA-256), a directory (its record's
#     digest) or a symbolic link (its target); `ChildKind` says which.
#   * `TreeDigest`: a SHA-256, `of(bytes)`, `from_hex` and `hex()`
#     (digest.mojo).
#   * `TstrError`: every refusal, a `TstrRefusal` and a message that begins
#     with the refusal's name in tierstore's design (error.mojo).
#
# The package is the pure codec: it reads no file, opens no connection and
# reads no clock. Storing a record as `trees/<digest>` and reading it back are
# the caller's, through an object store.
#
# Deps: `crypto` (SHA-256 and hex) and `encoding`, the rest of its closure.
# =============================================================================

from tstr_codec.digest import DIGEST_BYTES, TreeDigest
from tstr_codec.error import TstrError, TstrRefusal
from tstr_codec.record import (
    MAX_DIR_ENTRIES,
    MODE_MAX,
    TSTR_MAGIC,
    TSTR_VERSION,
    ChildKind,
    FolderChild,
    FolderRecord,
)
