# =============================================================================
# nfs3_server/tests/test_memory_tree.mojo — `MemoryTree`, and the value types
# a file system answers with.
# =============================================================================
#
# Each test holds that:
#   * entries are added under a directory with numbers from 2 up; a parent
#     that is not a directory, is not in the tree, or already holds the
#     name, and a name that is empty or holds a slash, are refused with
#     their status;
#   * a handle is the number's eight bytes and back; another length is
#     BADHANDLE, a number not in the tree STALE;
#   * attributes: a directory has two links and 4096 bytes, a file its
#     bytes, a link mode 0777 and its target's length, all the tree's owner,
#     group and time;
#   * LOOKUP finds `.`, `..` (the root's is the root) and each entry, and
#     refuses a missing name and a file;
#   * ACCESS grants only reading and looking up; READLINK appends a link's
#     target and refuses a file; READ answers the bytes in range, none past
#     the end or for no count, and refuses a directory;
#   * READDIR lists in the order added after a cookie, up to the entries
#     asked, says when it reaches the end, and refuses an unknown cookie and
#     a file;
#   * each status writes its RFC 1813 name, each file type its name, a time
#     its seconds and nine digits of nanoseconds; attributes are equal only
#     when every field is; the config's defaults are tierstore's.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from nfs3_server import (
    ACCESS3_DELETE,
    ACCESS3_EXECUTE,
    ACCESS3_EXTEND,
    ACCESS3_LOOKUP,
    ACCESS3_MODIFY,
    ACCESS3_READ,
    FATTR3_LEN,
    FHSIZE3,
    FSF3_CANSETTIME,
    FSF3_HOMOGENEOUS,
    FSF3_LINK,
    FSF3_SYMLINK,
    DirEntry,
    DirPage,
    FileAttr,
    FileId,
    FileType,
    MemoryTree,
    NfsConfig,
    NfsError,
    NfsStatus,
    NfsTime,
)


def _bytes(text: String) -> List[UInt8]:
    var out = List[UInt8]()
    for b in text.as_bytes():
        out.append(b)
    return out^


def _tree() raises -> MemoryTree:
    """The root (1) holds `d` (2) and `l` (4, to `d/f`); `d` holds `f` (3,
    the bytes `hello`) and `e` (5, a directory)."""
    var tree = MemoryTree(uid=7, gid=8, time=NfsTime(100, 200), root_mode=0o700)
    var d = tree.add_dir(tree.root(), "d")
    _ = tree.add_file(d, "f", _bytes("hello"), mode=0o600)
    _ = tree.add_symlink(tree.root(), "l", "d/f")
    _ = tree.add_dir(d, "e", mode=0o750)
    return tree^


def _refused_add(mut tree: MemoryTree, parent: UInt64, name: String) raises -> NfsStatus:
    try:
        _ = tree.add_file(FileId(parent), name, List[UInt8]())
    except e:
        return e.status
    return NfsStatus.OK


def _status_of_id(tree: MemoryTree, handle: List[UInt8]) -> NfsStatus:
    try:
        _ = tree.id_of(handle)
    except e:
        return e.status
    return NfsStatus.OK


def _status_of_lookup(mut tree: MemoryTree, dir: UInt64, name: String) -> NfsStatus:
    try:
        _ = tree.lookup(FileId(dir), _bytes(name))
    except e:
        return e.status
    return NfsStatus.OK


def _page(mut tree: MemoryTree, dir: UInt64, after: UInt64, most: Int) raises NfsError -> Tuple[List[UInt64], Bool]:
    var page = DirPage()
    tree.readdir(FileId(dir), FileId(after), most, page)
    var ids = List[UInt64]()
    for entry in page.entries:
        ids.append(entry.fileid.value)
    return (ids^, page.end)


# -----------------------------------------------------------------------------
# Tests.
# -----------------------------------------------------------------------------


def test_entries_are_numbered_from_2_and_bad_adds_are_refused() raises:
    var tree = _tree()
    assert_equal(tree.root(), FileId(1))
    assert_equal(tree.add_file(FileId(5), "g", List[UInt8]()), FileId(6))
    assert_equal(_refused_add(tree, 3, "x"), NfsStatus.NOTDIR)
    assert_equal(_refused_add(tree, 0, "x"), NfsStatus.STALE)
    assert_equal(_refused_add(tree, 99, "x"), NfsStatus.STALE)
    assert_equal(_refused_add(tree, 2, "f"), NfsStatus.EXIST)
    assert_equal(_refused_add(tree, 2, ""), NfsStatus.INVAL)
    assert_equal(_refused_add(tree, 2, "a/b"), NfsStatus.INVAL)
    assert_equal(_refused_add(tree, 2, "/"), NfsStatus.INVAL)
    assert_equal(_refused_add(tree, 2, "ff"), NfsStatus.OK, "a name longer than one there")
    assert_equal(_refused_add(tree, 2, "g"), NfsStatus.OK, "one as long as one there")


def test_a_handle_is_the_numbers_eight_bytes() raises:
    var tree = _tree()
    var handle = tree.handle_of(FileId(0x0102_0304_0506_0703))
    var expect: List[UInt8] = [1, 2, 3, 4, 5, 6, 7, 3]
    assert_equal(len(handle), 8)
    for i in range(8):
        assert_equal(handle[i], expect[i])
    assert_equal(tree.id_of(tree.handle_of(FileId(4))), FileId(4))
    assert_equal(_status_of_id(tree, List[UInt8](length=7, fill=0)), NfsStatus.BADHANDLE)
    assert_equal(_status_of_id(tree, List[UInt8](length=9, fill=0)), NfsStatus.BADHANDLE)
    assert_equal(_status_of_id(tree, List[UInt8]()), NfsStatus.BADHANDLE)
    assert_equal(_status_of_id(tree, tree.handle_of(FileId(0))), NfsStatus.STALE)
    assert_equal(_status_of_id(tree, tree.handle_of(FileId(6))), NfsStatus.STALE)
    assert_equal(_status_of_id(tree, tree.handle_of(FileId(UInt64.MAX))), NfsStatus.STALE)
    tree.authorize(None)


def test_attributes_of_each_kind_of_file() raises:
    var tree = _tree()
    var root = tree.getattr(FileId(1))
    assert_equal(root.kind, FileType.DIR)
    assert_equal(root.mode, 0o700)
    assert_equal(root.nlink, 2)
    assert_equal(root.size, 4096)
    var file = tree.getattr(FileId(3))
    assert_equal(file.kind, FileType.REG)
    assert_equal(file.mode, 0o600)
    assert_equal(file.nlink, 1)
    assert_equal(file.size, 5)
    assert_equal(file.used, 5)
    assert_equal(file.uid, 7)
    assert_equal(file.gid, 8)
    assert_equal(file.fsid, 1)
    assert_equal(file.fileid, FileId(3))
    assert_equal(file.rdev_major, 0)
    assert_equal(file.atime, NfsTime(100, 200))
    assert_equal(file.mtime, NfsTime(100, 200))
    assert_equal(file.ctime, NfsTime(100, 200))
    var link = tree.getattr(FileId(4))
    assert_equal(link.kind, FileType.LNK)
    assert_equal(link.mode, 0o777)
    assert_equal(link.size, 3)
    assert_equal(tree.getattr(FileId(5)).mode, 0o750)


def test_lookup_finds_dot_dotdot_and_entries() raises:
    var tree = _tree()
    assert_equal(tree.lookup(FileId(2), _bytes(".")), FileId(2))
    assert_equal(tree.lookup(FileId(2), _bytes("..")), FileId(1))
    assert_equal(tree.lookup(FileId(1), _bytes("..")), FileId(1), "the root's parent is the root")
    assert_equal(tree.lookup(FileId(2), _bytes("f")), FileId(3))
    assert_equal(tree.lookup(FileId(2), _bytes("e")), FileId(5))
    assert_equal(_status_of_lookup(tree, 2, "g"), NfsStatus.NOENT)
    assert_equal(_status_of_lookup(tree, 2, "..."), NfsStatus.NOENT)
    assert_equal(_status_of_lookup(tree, 2, ".x"), NfsStatus.NOENT)
    assert_equal(_status_of_lookup(tree, 3, "x"), NfsStatus.NOTDIR)
    assert_equal(_status_of_lookup(tree, 9, "x"), NfsStatus.STALE)


def test_access_readlink_and_read() raises:
    var tree = _tree()
    var all = ACCESS3_READ | ACCESS3_LOOKUP | ACCESS3_MODIFY | ACCESS3_EXTEND | ACCESS3_DELETE | ACCESS3_EXECUTE
    assert_equal(tree.access(FileId(3), None, all), ACCESS3_READ | ACCESS3_LOOKUP)
    assert_equal(tree.access(FileId(3), None, ACCESS3_MODIFY), 0)
    var target = _bytes(">")
    tree.readlink(FileId(4), target)
    assert_equal(String(unsafe_from_utf8=Span(target)), ">d/f", "appended")
    var got = List[UInt8]()
    tree.read(FileId(3), 1, 3, got)
    assert_equal(String(unsafe_from_utf8=Span(got)), "ell")
    tree.read(FileId(3), 3, 100, got)
    assert_equal(String(unsafe_from_utf8=Span(got)), "elllo", "to the end")
    tree.read(FileId(3), 5, 10, got)
    tree.read(FileId(3), 1 << 40, 10, got)
    tree.read(FileId(3), 0, 0, got)
    tree.read(FileId(3), 0, -4, got)
    assert_equal(len(got), 5, "nothing past the end or for no count")
    var statuses = List[NfsStatus]()
    try:
        _ = tree.access(FileId(77), None, ACCESS3_READ)
    except e:
        statuses.append(e.status)
    try:
        tree.readlink(FileId(3), target)
    except e:
        statuses.append(e.status)
    try:
        tree.read(FileId(2), 0, 1, got)
    except e:
        statuses.append(e.status)
    try:
        tree.read(FileId(4), 0, 1, got)
    except e:
        statuses.append(e.status)
    var expect: List[NfsStatus] = [NfsStatus.STALE, NfsStatus.INVAL, NfsStatus.INVAL, NfsStatus.INVAL]
    assert_equal(len(statuses), len(expect))
    for i in range(len(expect)):
        assert_equal(statuses[i], expect[i])


def test_readdir_lists_in_order_after_a_cookie() raises:
    var tree = _tree()
    _ = tree.add_file(FileId(2), "z", List[UInt8]())  # 6
    var whole = _page(tree, 2, 0, 10)
    var ids: List[UInt64] = [3, 5, 6]
    assert_equal(len(whole[0]), 3)
    for i in range(3):
        assert_equal(whole[0][i], ids[i])
    assert_true(whole[1])
    var after = _page(tree, 2, 3, 1)
    assert_equal(len(after[0]), 1)
    assert_equal(after[0][0], 5)
    assert_false(after[1], "one left")
    var last = _page(tree, 2, 5, 1)
    assert_equal(last[0][0], 6)
    assert_true(last[1])
    var past = _page(tree, 2, 6, 4)
    assert_equal(len(past[0]), 0)
    assert_true(past[1])
    var none = _page(tree, 2, 0, 0)
    assert_equal(len(none[0]), 0)
    assert_false(none[1])
    var negative = _page(tree, 2, 0, -1)
    assert_equal(len(negative[0]), 0)
    var empty = _page(tree, 5, 0, 4)
    assert_equal(len(empty[0]), 0)
    assert_true(empty[1])
    var page = DirPage()
    tree.readdir(FileId(1), FileId(0), 1, page)
    assert_equal(String(unsafe_from_utf8=Span(page.entries[0].name)), "d")
    assert_equal(page.entries[0].attr.kind, FileType.DIR)
    var statuses = List[NfsStatus]()
    try:
        _ = _page(tree, 2, 4, 1)
    except e:
        statuses.append(e.status)
    try:
        _ = _page(tree, 3, 0, 1)
    except e:
        statuses.append(e.status)
    assert_equal(len(statuses), 2)
    assert_equal(statuses[0], NfsStatus.BAD_COOKIE, "4 is not an entry of 2")
    assert_equal(statuses[1], NfsStatus.NOTDIR)


def test_each_status_writes_its_name() raises:
    var statuses = List[NfsStatus]()
    var names = List[String]()
    statuses.append(NfsStatus.OK)
    names.append("NFS3_OK")
    statuses.append(NfsStatus.PERM)
    names.append("NFS3ERR_PERM")
    statuses.append(NfsStatus.NOENT)
    names.append("NFS3ERR_NOENT")
    statuses.append(NfsStatus.IO)
    names.append("NFS3ERR_IO")
    statuses.append(NfsStatus.NXIO)
    names.append("NFS3ERR_NXIO")
    statuses.append(NfsStatus.ACCES)
    names.append("NFS3ERR_ACCES")
    statuses.append(NfsStatus.EXIST)
    names.append("NFS3ERR_EXIST")
    statuses.append(NfsStatus.XDEV)
    names.append("NFS3ERR_XDEV")
    statuses.append(NfsStatus.NODEV)
    names.append("NFS3ERR_NODEV")
    statuses.append(NfsStatus.NOTDIR)
    names.append("NFS3ERR_NOTDIR")
    statuses.append(NfsStatus.ISDIR)
    names.append("NFS3ERR_ISDIR")
    statuses.append(NfsStatus.INVAL)
    names.append("NFS3ERR_INVAL")
    statuses.append(NfsStatus.FBIG)
    names.append("NFS3ERR_FBIG")
    statuses.append(NfsStatus.NOSPC)
    names.append("NFS3ERR_NOSPC")
    statuses.append(NfsStatus.ROFS)
    names.append("NFS3ERR_ROFS")
    statuses.append(NfsStatus.MLINK)
    names.append("NFS3ERR_MLINK")
    statuses.append(NfsStatus.NAMETOOLONG)
    names.append("NFS3ERR_NAMETOOLONG")
    statuses.append(NfsStatus.NOTEMPTY)
    names.append("NFS3ERR_NOTEMPTY")
    statuses.append(NfsStatus.DQUOT)
    names.append("NFS3ERR_DQUOT")
    statuses.append(NfsStatus.STALE)
    names.append("NFS3ERR_STALE")
    statuses.append(NfsStatus.REMOTE)
    names.append("NFS3ERR_REMOTE")
    statuses.append(NfsStatus.BADHANDLE)
    names.append("NFS3ERR_BADHANDLE")
    statuses.append(NfsStatus.NOT_SYNC)
    names.append("NFS3ERR_NOT_SYNC")
    statuses.append(NfsStatus.BAD_COOKIE)
    names.append("NFS3ERR_BAD_COOKIE")
    statuses.append(NfsStatus.NOTSUPP)
    names.append("NFS3ERR_NOTSUPP")
    statuses.append(NfsStatus.TOOSMALL)
    names.append("NFS3ERR_TOOSMALL")
    statuses.append(NfsStatus.SERVERFAULT)
    names.append("NFS3ERR_SERVERFAULT")
    statuses.append(NfsStatus.BADTYPE)
    names.append("NFS3ERR_BADTYPE")
    statuses.append(NfsStatus.JUKEBOX)
    names.append("NFS3ERR_JUKEBOX")
    statuses.append(NfsStatus(3))
    names.append("NFS3ERR_UNKNOWN")
    for i in range(len(statuses)):
        assert_equal(String(statuses[i]), names[i])
    var values: List[UInt32] = [0, 1, 2, 5, 6, 13, 17, 18, 19, 20, 21, 22, 27, 28, 30, 31, 63, 66, 69, 70, 71]
    for i in range(len(values)):
        assert_equal(statuses[i].value, values[i], "RFC 1813's number")
    for i in range(8):
        assert_equal(statuses[len(values) + i].value, UInt32(10001 + i))
    var error = NfsError(NfsStatus.STALE, "no file 9")
    assert_equal(String(error), "no file 9")
    assert_equal(String(NfsError(NfsStatus.IO)), "")


def test_file_types_times_and_ids_write_their_names() raises:
    var types = List[FileType]()
    var type_names = List[String]()
    types.append(FileType.REG)
    type_names.append("NF3REG")
    types.append(FileType.DIR)
    type_names.append("NF3DIR")
    types.append(FileType.BLK)
    type_names.append("NF3BLK")
    types.append(FileType.CHR)
    type_names.append("NF3CHR")
    types.append(FileType.LNK)
    type_names.append("NF3LNK")
    types.append(FileType.SOCK)
    type_names.append("NF3SOCK")
    types.append(FileType.FIFO)
    type_names.append("NF3FIFO")
    types.append(FileType(0))
    type_names.append("NF3_UNKNOWN")
    types.append(FileType(8))
    type_names.append("NF3_UNKNOWN")
    for i in range(len(types)):
        assert_equal(String(types[i]), type_names[i])
        if i < 7:
            assert_equal(types[i].value, UInt32(i + 1))
    assert_equal(String(NfsTime(12, 5)), "12.000000005")
    assert_equal(String(NfsTime(0, 999_999_999)), "0.999999999")
    assert_equal(String(NfsTime(1, 0)), "1.000000000")
    assert_false(NfsTime(1, 2) == NfsTime(1, 3))
    assert_false(NfsTime(1, 2) == NfsTime(2, 2))
    assert_equal(String(FileId(42)), "42")
    assert_false(FileId(1) == FileId(2))


def test_attributes_are_equal_only_when_every_field_is() raises:
    var tree = _tree()
    var a = tree.getattr(FileId(3))
    assert_true(a == tree.getattr(FileId(3)))
    var b = a
    b.mode = 0o601
    assert_false(a == b)
    var c = a
    c.mtime = NfsTime(100, 201)
    assert_false(a == c)
    assert_false(a == tree.getattr(FileId(2)))
    var entry = DirEntry(FileId(3), _bytes("f"), a)
    var page = DirPage()
    assert_false(page.end)
    page.push(entry^)
    assert_equal(len(page.entries), 1)


def test_the_config_defaults_and_constants() raises:
    var config = NfsConfig()
    assert_equal(config.port, 0)
    assert_equal(config.export, "/")
    assert_equal(config.rtmax, 1 << 20)
    assert_equal(config.rtpref, 1 << 20)
    assert_equal(config.rtmult, 4096)
    assert_equal(config.wtmax, 0)
    assert_equal(config.dtpref, 1 << 20)
    assert_equal(config.maxfilesize, UInt64.MAX >> 1)
    assert_equal(config.time_delta, NfsTime(1, 0))
    assert_equal(config.properties, FSF3_SYMLINK | FSF3_HOMOGENEOUS)
    assert_equal(config.max_dir_page, 4096)
    assert_equal(config.max_call_bytes, (1 << 20) + 4096)
    assert_equal(FSF3_LINK, 1)
    assert_equal(FSF3_CANSETTIME, 0x10)
    assert_equal(FHSIZE3, 64)
    assert_equal(FATTR3_LEN, 84)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
