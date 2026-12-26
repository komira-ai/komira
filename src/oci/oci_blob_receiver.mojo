# =============================================================================
# oci_blob_receiver.mojo — where a pulled blob's bytes go as they arrive, and
#   the check that keeps a blob only once it is the blob its digest names.
# =============================================================================
#
# A blob is written to `<path>.partial` piece by piece. Each piece is counted
# against the descriptor's size BEFORE it is hashed or written: a piece that
# would take the blob past its declared size is refused and not written, so a
# registry that serves more than it declared fills no more than the declared
# size of the disk. After the last piece the size and the sha256 are checked,
# and only then does the file get its name: `<path>.partial` is linked as
# `<path>` (a name that is taken is never replaced) and the partial name is
# removed. A blob that fails any check is never at `<path>`, and `abandon`
# removes the partial file.
#
# `<path>` must be in a directory the caller owns: the partial file is
# created with an ordinary open, and nothing else may be writing there.
#
# Owned String fields, a hasher and a file handle. No pointer, no wildcard
# origin.
# =============================================================================

from std.io import FileHandle
from std.os import remove

from crypto import Sha256, hex_lower_array_32
from libc.path_calls import LinkAnswer, link_create_only, lstat

from .oci_digest import validate_digest_format
from .oci_pull_manifest import OciBlobDescriptor


comptime BLOB_PARTIAL_SUFFIX: String = ".partial"
"""What a blob's name carries while it is unverified."""


struct OciBlobReceiver(Movable, Deinitable):
    """Receives one blob into a file. See the file header."""

    var _digest: String
    var _size: Int
    var _path: String
    var _partial: String
    var _hasher: Sha256
    var _got: Int
    var _file: Optional[FileHandle]

    def __init__(out self, blob: OciBlobDescriptor, var path: String) raises:
        """A receiver of `blob` for `path`. Raises when the descriptor's digest
        is malformed, its size is negative, or a file is already at `path`;
        otherwise creates `<path>.partial` empty."""
        validate_digest_format(blob.digest, String("the blob descriptor"))
        if blob.size < 0:
            raise Error(
                String("oci pull: the blob ") + blob.digest + String(" has a negative size")
            )
        if lstat(path):
            raise Error(
                String("oci pull: a file is already at '")
                + path
                + String("'; a pull never replaces one")
            )
        self._digest = blob.digest.copy()
        self._size = blob.size
        self._partial = path + BLOB_PARTIAL_SUFFIX
        self._path = path^
        self._hasher = Sha256()
        self._got = 0
        self._file = FileHandle(self._partial, "w")

    def received_bytes(self) -> Int:
        """The bytes taken so far."""
        return self._got

    def accept(mut self, piece: Span[UInt8, _]) raises:
        """Take the next piece of the blob. Raises, writing nothing, when the
        piece would take the blob past its declared size."""
        if not self._file:
            raise Error(
                String("oci pull: the receiver of ") + self._digest + String(" is closed")
            )
        if self._got + len(piece) > self._size:
            raise Error(
                String("oci pull: the blob ")
                + self._digest
                + String(" is longer than the ")
                + String(self._size)
                + String(" bytes its descriptor declares")
            )
        self._hasher.update(piece)
        self._file.value().write_bytes(piece)
        self._got += len(piece)

    def finish(mut self) raises:
        """Check the size and the digest of what was taken, then give the file
        its name. Raises naming the check that failed; the caller then calls
        `abandon`."""
        if self._got != self._size:
            raise Error(
                String("oci pull: the blob ")
                + self._digest
                + String(" ended after ")
                + String(self._got)
                + String(" of the ")
                + String(self._size)
                + String(" bytes its descriptor declares")
            )
        var out = Array[UInt8, 32](fill=UInt8(0))
        self._hasher.finalize_into(out)
        var actual = String("sha256:") + hex_lower_array_32(out)
        if actual != self._digest:
            raise Error(
                String("oci pull: the blob ")
                + self._digest
                + String(" was served as bytes that hash to ")
                + actual
            )
        # Closed here with its error raised: a write the disk did not take
        # shows up as a failed close, and the blob must not be named then.
        self._file.value().close()
        self._file = None
        var answer = link_create_only(self._partial, self._path)
        try:
            remove(self._partial)
        except:
            pass  # the blob is at `<path>`; a stray partial name is harmless
        if answer == LinkAnswer.EXISTS:
            raise Error(
                String("oci pull: a file is already at '")
                + self._path
                + String("'; a pull never replaces one")
            )

    def abandon(mut self):
        """Close and remove the partial file. Never raises: it runs on a path
        that is already raising."""
        self._close()
        try:
            if lstat(self._partial):
                remove(self._partial)
        except:
            pass

    def _close(mut self):
        if self._file:
            try:
                self._file.value().close()
            except:
                pass
            self._file = None
