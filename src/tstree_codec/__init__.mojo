# =============================================================================
# tstree_codec — tierstore's tree lists and tree manifest, read and written
# as pure bytes: the version 1 list (JSON Lines), the version 2 list
# (`TSTREE`), the L2 list (`TSL2TREE`) with its CRC-32C header check and its
# pack roots, the version 1 tree manifest and its `flatten`, and an in-place
# reader of a version 2 list (`ListImage`).
# =============================================================================
#
# Each format is tierstore's, byte for byte (komira-ai/tierstore:
# `crates/tierstore/src/tree_list*.rs`, `tree_manifest.rs`,
# `tree_image_list.rs`, and `crates/tierstore-list`); the fixtures of
# tests/fixtures are tierstore's own, copied. A tree is made of the
# records of `tstr_codec`, on which this package depends. Every refusal is
# a `TstreeError`; README.md lists them by format.
#
# Modules:
#   error.mojo           `TstreeRefusal`, `TstreeError`
#   image.mojo           `ListImage`: a version 2 list read in place
#   l2_read.mojo         `TreeListL2`, `open_sidecar`, `pack_root_of`
#   l2_types.mojo        the values `TreeListL2` gives
#   l2_write.mojo        `CellHasher`, `sidecar_from_v2`, `sidecar_key`
#   list_v1.mojo         the version 1 list: `TreeList`, `parse_tree_list`
#   list_v2.mojo         the version 2 list: `TreeListV2`
#   list_v2_encode.mojo  `encode_v2`
#   manifest.mojo        `parse_manifest`, `flatten`
#   util.mojo            numbers, UTF-8, names, order, quoting (private)
#   walk.mojo            the one walk of the entries; `ListSpan`, `SpanSink`
# =============================================================================

from tstree_codec.error import TstreeError, TstreeRefusal
from tstree_codec.image import ImageEntry, ImageKind, ImageRange, ListImage
from tstree_codec.l2_read import (
    CELL_BYTES,
    CELL_DIGEST_SHA256,
    CELL_SHIFT,
    EXTENSION_REQUIRED,
    L2_HEADER_LEN,
    L2_MAGIC,
    PACK_FULLY_COVERED,
    PACK_SHARED,
    TreeListL2,
    open_sidecar,
    pack_root_of,
)
from tstree_codec.l2_types import (
    L2Shape,
    Node,
    NodeKind,
    NodeRange,
    PackRange,
    PackRecord,
)
from tstree_codec.l2_write import (
    SIDECAR_PREFIX,
    CellHasher,
    PackCells,
    PackInfo,
    PackSource,
    sidecar_from_v2,
    sidecar_key,
    sidecar_key_under,
)
from tstree_codec.list_v1 import (
    MAX_NAME_BYTES,
    MAX_PATH_BYTES,
    MAX_TARGET_BYTES,
    MAX_TREE_LIST_BYTES,
    TREE_LIST_PREFIX,
    ListEntry,
    ListKind,
    TreeList,
    parse_tree_list,
    tree_list_digest,
    tree_list_key,
)
from tstree_codec.list_v2 import (
    MAX_KEY_BYTES,
    TREE_LIST_V2_MAGIC,
    ListRange,
    TreeListV2,
    is_tree_list_v2,
)
from tstree_codec.list_v2_encode import RANGE_MERGE_GAP, encode_v2
from tstree_codec.manifest import (
    MAX_MANIFEST_BYTES,
    MAX_TREE_DEPTH,
    MAX_TREE_ENTRIES,
    ManifestKind,
    ManifestSource,
    TreeChild,
    TreeEntry,
    TreeManifest,
    flatten,
    parse_manifest,
)
from tstree_codec.walk import ListSpan, NoSpans, SpanSink
