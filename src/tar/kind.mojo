# =============================================================================
# tar/kind.mojo — the type of an entry: its header's typeflag byte.
# =============================================================================


@fieldwise_init
struct TarKind(Equatable, ImplicitlyCopyable, Writable):
    """An entry's type: the typeflag byte of its header, as it is. The
    values below are the ones POSIX and GNU name; the reader gives any
    other byte as it finds it (`TarKind(0)` is the type of an old regular
    file). It writes the name of a value below, else `TYPEFLAG_` and the
    byte's decimal value (`TYPEFLAG_90` for `Z`)."""

    var typeflag: Int

    comptime REGULAR = TarKind(48)
    """`0`: a regular file."""
    comptime HARD_LINK = TarKind(49)
    """`1`: another name of an earlier entry, its link target."""
    comptime SYMLINK = TarKind(50)
    """`2`: a symbolic link to its link target."""
    comptime CHAR_DEVICE = TarKind(51)
    """`3`: a character device."""
    comptime BLOCK_DEVICE = TarKind(52)
    """`4`: a block device."""
    comptime DIRECTORY = TarKind(53)
    """`5`: a directory."""
    comptime FIFO = TarKind(54)
    """`6`: a named pipe."""
    comptime CONTIGUOUS = TarKind(55)
    """`7`: a contiguous file, which readers take as a regular file."""
    comptime PAX_HEADER = TarKind(120)
    """`x`: a PAX extended header for the next entry. The reader gives it as
    an entry of its own and does not apply it."""
    comptime PAX_GLOBAL = TarKind(103)
    """`g`: a PAX extended header for every later entry. The reader gives it
    as an entry of its own and does not apply it."""
    comptime GNU_LONG_NAME = TarKind(76)
    """`L`: a GNU record holding the next entry's path. The reader applies
    it and does not give it as an entry."""
    comptime GNU_LONG_LINK = TarKind(75)
    """`K`: a GNU record holding the next entry's link target. The reader
    applies it and does not give it as an entry."""

    def __eq__(self, other: Self) -> Bool:
        return self.typeflag == other.typeflag

    def write_to(self, mut writer: Some[Writer]):
        var t = self.typeflag
        if t >= 48 and t <= 55:
            var names: List[String] = [
                "REGULAR",
                "HARD_LINK",
                "SYMLINK",
                "CHAR_DEVICE",
                "BLOCK_DEVICE",
                "DIRECTORY",
                "FIFO",
                "CONTIGUOUS",
            ]
            writer.write(names[t - 48])
        elif t == 120:
            writer.write("PAX_HEADER")
        elif t == 103:
            writer.write("PAX_GLOBAL")
        elif t == 76:
            writer.write("GNU_LONG_NAME")
        elif t == 75:
            writer.write("GNU_LONG_LINK")
        else:
            writer.write("TYPEFLAG_", t)
