# =============================================================================
# hostkeeper_hook/os_error.mojo -- a failed call of the system, as text.
# =============================================================================
#
# `OsError` is what a file-system call of the package raises: the errno the
# system answered (0 for a refusal of the package's own, such as a file that
# is not a regular file) and the text, in the form the Rust crate's
# `io::Error` writes, so a hook's message reads the same from either:
# "No such file or directory (os error 2)" for an errno, the bare text for a
# refusal of the package's own.
# =============================================================================


struct OsError(Copyable, Movable, Writable):
    """A failed call of the system (`errno` > 0) or a refusal of the
    package's own (`errno` 0), with its text."""

    var errno: Int
    """The system's errno, or 0 for a refusal of the package's own."""
    var message: String
    """The text: the system's for an errno, followed by ` (os error N)`."""

    def __init__(out self, errno: Int, var message: String):
        self.errno = errno
        self.message = message^

    @staticmethod
    def own(var message: String) -> OsError:
        """A refusal of the package's own: no errno, the text alone."""
        return OsError(0, message^)

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)
