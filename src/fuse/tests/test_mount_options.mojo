# =============================================================================
# fuse/tests/test_mount_options.mojo — the options of a mount, as the strings
# `mount(2)` and `fusermount3` read, and the values refused before a mount.
# =============================================================================
#
# The cases are those of `crates/tsfuse/tests/mount_options.rs` (SHA-256
# 26f6833110378142296c71c1710607dfbf4afa6ea5b53db4e277b765d1999b60) and of
# `the_mount_flags_are_those_set` in `crates/tsfuse/src/mount.rs` (SHA-256
# 8652ee1f6e44f685f006f1eebcfff60baaf6289b1ba1eb70197aa5c6123a95c3) of
# komira-ai/tierstore. Each test holds that:
#   * a tree mount writes every option it sets in the `mount(2)` data string
#     and in the `fusermount3 -o` string, in their order, and mounts type
#     `fuse.tsfuse`;
#   * the put mount is the tree mount without `ro`;
#   * each option is written only when it is set, alone in both strings, and
#     a mount with no subtype is type `fuse`;
#   * the `mount(2)` flags are those set: read-only, nosuid, nodev;
#   * an fsname or a subtype that is empty or holds a comma, `=`, NUL or an
#     ASCII whitespace byte is refused `INVALID_OPTION`, naming the option and
#     the value, a byte outside printable ASCII written `\xNN`; a value of
#     other bytes is taken.
# =============================================================================

from std.testing import TestSuite, assert_equal, assert_false, assert_true

from fuse import MountOptions, MountRefusal
from fuse.mount_options import _FLAG_NODEV, _FLAG_NOSUID, _FLAG_RDONLY


def _none() -> MountOptions:
    """Every flag off, fsname `f`, no subtype."""
    var o = MountOptions.tree("f")
    o.read_only = False
    o.nosuid = False
    o.nodev = False
    o.default_permissions = False
    o.allow_other = False
    o.subtype = None
    return o^


def test_a_tree_mount_renders_every_option() raises:
    var tree = MountOptions.tree("tierstore")
    assert_equal(
        tree.kernel_data(7, 1000, 1001),
        "fd=7,rootmode=40000,user_id=1000,group_id=1001,"
        "default_permissions,allow_other",
    )
    assert_equal(
        tree.fusermount_options(),
        "ro,nosuid,nodev,default_permissions,allow_other,"
        "fsname=tierstore,subtype=tsfuse",
    )
    assert_equal(tree.fstype(), "fuse.tsfuse")
    tree.check()


def test_the_put_mount_is_the_tree_mount_writable() raises:
    var put = MountOptions.put("tierstore-put")
    assert_false(put.read_only)
    assert_equal(
        put.fusermount_options(),
        "nosuid,nodev,default_permissions,allow_other,"
        "fsname=tierstore-put,subtype=tsfuse",
    )
    put.read_only = True
    assert_equal(
        put.fusermount_options(),
        MountOptions.tree("tierstore-put").fusermount_options(),
    )
    assert_equal(
        put.kernel_data(3, 0, 0),
        MountOptions.tree("tierstore-put").kernel_data(3, 0, 0),
    )


def test_each_option_is_written_only_when_set() raises:
    var none = _none()
    assert_equal(none.kernel_data(3, 0, 0), "fd=3,rootmode=40000,user_id=0,group_id=0")
    assert_equal(none.fusermount_options(), "fsname=f")
    assert_equal(none.fstype(), "fuse")
    none.check()

    var ro = _none()
    ro.read_only = True
    assert_equal(ro.kernel_data(3, 0, 0), "fd=3,rootmode=40000,user_id=0,group_id=0")
    assert_equal(ro.fusermount_options(), "ro,fsname=f")

    var nosuid = _none()
    nosuid.nosuid = True
    assert_equal(nosuid.kernel_data(3, 0, 0), "fd=3,rootmode=40000,user_id=0,group_id=0")
    assert_equal(nosuid.fusermount_options(), "nosuid,fsname=f")

    var nodev = _none()
    nodev.nodev = True
    assert_equal(nodev.kernel_data(3, 0, 0), "fd=3,rootmode=40000,user_id=0,group_id=0")
    assert_equal(nodev.fusermount_options(), "nodev,fsname=f")

    var perms = _none()
    perms.default_permissions = True
    assert_equal(
        perms.kernel_data(3, 0, 0),
        "fd=3,rootmode=40000,user_id=0,group_id=0,default_permissions",
    )
    assert_equal(perms.fusermount_options(), "default_permissions,fsname=f")

    var other = _none()
    other.allow_other = True
    assert_equal(
        other.kernel_data(3, 0, 0),
        "fd=3,rootmode=40000,user_id=0,group_id=0,allow_other",
    )
    assert_equal(other.fusermount_options(), "allow_other,fsname=f")

    var sub = _none()
    sub.subtype = String("x")
    assert_equal(sub.fusermount_options(), "fsname=f,subtype=x")
    assert_equal(sub.fstype(), "fuse.x")


def test_the_mount_flags_are_those_set() raises:
    assert_equal(
        MountOptions.tree("t")._flags(), _FLAG_RDONLY | _FLAG_NOSUID | _FLAG_NODEV
    )
    assert_equal(MountOptions.put("p")._flags(), _FLAG_NOSUID | _FLAG_NODEV)
    assert_equal(_none()._flags(), 0)


def _refusal_of(options: MountOptions) raises -> String:
    """The message `check` raises, with its refusal's name before it; empty
    when it takes the options."""
    try:
        options.check()
    except e:
        assert_true(e.refusal == MountRefusal.INVALID_OPTION)
        assert_equal(e.errno, 0)
        return String(e.refusal) + ": " + e.message
    return String()


def test_a_value_that_would_break_the_option_string_is_refused() raises:
    # Each value as given, and as the message writes it.
    var bad: List[String] = [
        "", "a,b", "a=b", "a\0b", "a b", "a\tb", "a\nb", "a\x0bb", "a\x0cb", "a\rb",
    ]
    var shown: List[String] = [
        "", "a,b", "a=b", "a\\x00b", "a b", "a\\x09b", "a\\x0ab", "a\\x0bb",
        "a\\x0cb", "a\\x0db",
    ]
    for i in range(len(bad)):
        var fsname = MountOptions.tree("ok")
        fsname.fsname = bad[i]
        assert_equal(
            _refusal_of(fsname),
            "INVALID_OPTION: mount option fsname=\""
            + shown[i]
            + "\" is empty or holds a comma, '=', NUL or whitespace",
        )
        var subtype = MountOptions.tree("ok")
        subtype.subtype = bad[i]
        assert_equal(
            _refusal_of(subtype),
            "INVALID_OPTION: mount option subtype=\""
            + shown[i]
            + "\" is empty or holds a comma, '=', NUL or whitespace",
        )


def test_a_byte_outside_printable_ascii_is_shown_by_its_value() raises:
    var o = MountOptions.tree("ok")
    o.fsname = "é,\x7f"
    assert_equal(
        _refusal_of(o),
        "INVALID_OPTION: mount option fsname=\"\\xc3\\xa9,\\x7f\" is empty or"
        " holds a comma, '=', NUL or whitespace",
    )


def test_other_bytes_are_taken() raises:
    var o = MountOptions.tree("tierstore:é-~_.")
    o.subtype = String("tsfuse2")
    assert_equal(_refusal_of(o), "")
    assert_equal(o.fusermount_options().count("fsname=tierstore:é-~_."), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
