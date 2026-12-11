# =============================================================================
# hostkeeper_hook tests: the release link on the real file system.
# =============================================================================
#
# What these tests hold, ported from `crates/js-update-hook/tests/ports.rs`
# of komira-ai/jobscheduler (the unit manager's tests are in
# test_ports.mojo). Every test works in a folder of its own under the run's
# scratch directory:
#   * `read_link` and `SystemLink.target` tell an absent path, a link and a
#     regular file apart; `real_path` and `SystemLink.real` follow every link
#     and tell an absent path from one that cannot be resolved;
#   * `points_at`, `leads_to` and `same_dir` compare places by real path
#     through a symlinked folder (the shape of a Mac's `/var`), and a missing
#     or dangling path is on nothing, not an error;
#   * `resolved` reads a target by name from the link's folder;
#   * `swap_link` and `SystemLink.relink` make and repoint the link
#     atomically, leave nothing behind, clear a leftover of an interrupted
#     swap, never replace what is not a link, and fail without a folder.
# =============================================================================

# FFI-BOUNDARY: this test sets up its scratch folders with libc (`chdir`).
# Every pointer passed is a NUL-terminated path or a buffer owned by a local
# `String` or `List` of the calling helper, alive across the synchronous call;
# libc keeps none of them, and nothing is allocated that the test must free.

from runtime_paths import test_tmpdir
from std.ffi import external_call
from std.os import listdir, makedirs
from std.os.path import exists
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from hostkeeper_hook._ffi import _symlink
from hostkeeper_hook.link import (
    SystemLink,
    leads_to,
    points_at,
    read_link,
    real_path,
    resolved,
    same_dir,
    swap_link,
)
from hostkeeper_hook.ports import PortErrorKind


# --- helpers -----------------------------------------------------------------


def _shown(value: Optional[String]) -> String:
    """`Some(text)` or `None`, so an assertion can compare either."""
    if value:
        return "Some(" + value.value() + ")"
    return "None"


def _real(path: String) raises -> String:
    var got: Optional[String]
    try:
        got = real_path(path)
    except e:
        raise Error("real_path raised: " + String(e))
    if not got:
        raise Error("nothing at " + path)
    return got.value()


def _scratch(name: String) raises -> String:
    """A new folder of the test's own under the run's scratch directory, by
    its real path."""
    var path = _real(test_tmpdir()) + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _dir(path: String) raises:
    makedirs(path, exist_ok=True)


def _file(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _text(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _link(target: String, path: String) raises:
    var rc = _symlink(target, path)
    if rc != 0:
        raise Error("symlink " + path + " failed: " + String(Int(rc)))


def _names(dir: String) raises -> List[String]:
    return listdir(dir)


def _has(names: List[String], name: String) -> Bool:
    for i in range(len(names)):
        if names[i] == name:
            return True
    return False


def _read(link: String) raises -> String:
    """`Some(target)` or `None` of `read_link`."""
    var got: Optional[String]
    try:
        got = read_link(link)
    except e:
        raise Error("read_link raised: " + String(e))
    return _shown(got)


def _read_fails(link: String) -> Bool:
    try:
        _ = read_link(link)
    except:
        return True
    return False


def _real_of(path: String) raises -> String:
    var got: Optional[String]
    try:
        got = real_path(path)
    except e:
        raise Error("real_path raised: " + String(e))
    return _shown(got)


def _real_fails(path: String) -> Bool:
    try:
        _ = real_path(path)
    except:
        return True
    return False


def _swap(link: String, target: String) raises:
    try:
        swap_link(link, target)
    except e:
        raise Error("swap_link raised: " + String(e))


def _swap_fails(link: String, target: String) -> Bool:
    try:
        swap_link(link, target)
    except:
        return True
    return False


def _target_of(link: String) raises -> String:
    return _read(link)


def _points(link: String, dir: String) raises -> Bool:
    var port = SystemLink()
    var got: Bool
    try:
        got = points_at(port, link, dir)
    except e:
        raise Error("points_at raised: " + String(e))
    return got


def _points_io_error(link: String, dir: String) -> Bool:
    var port = SystemLink()
    try:
        _ = points_at(port, link, dir)
    except e:
        return e.kind == PortErrorKind.IO
    return False


def _same(a: String, b: String) raises -> Bool:
    var port = SystemLink()
    var got: Bool
    try:
        got = same_dir(port, a, b)
    except e:
        raise Error("same_dir raised: " + String(e))
    return got


def _same_io_error(a: String, b: String) -> Bool:
    var port = SystemLink()
    try:
        _ = same_dir(port, a, b)
    except e:
        return e.kind == PortErrorKind.IO
    return False


def _leads(link: String, target: String, dir: String) raises -> Bool:
    var port = SystemLink()
    var got: Bool
    try:
        got = leads_to(port, link, target, dir)
    except e:
        raise Error("leads_to raised: " + String(e))
    return got


def _port_target(link: String) raises -> String:
    var port = SystemLink()
    var got: Optional[String]
    try:
        got = port.target(link)
    except e:
        raise Error("target raised: " + String(e))
    return _shown(got)


def _port_target_io_error(link: String) -> Bool:
    var port = SystemLink()
    try:
        _ = port.target(link)
    except e:
        return e.kind == PortErrorKind.IO
    return False


def _port_real(path: String) raises -> String:
    var port = SystemLink()
    var got: Optional[String]
    try:
        got = port.real(path)
    except e:
        raise Error("real raised: " + String(e))
    return _shown(got)


def _port_real_io_error(path: String) -> Bool:
    var port = SystemLink()
    try:
        _ = port.real(path)
    except e:
        return e.kind == PortErrorKind.IO
    return False


def _relink(link: String, target: String) raises:
    var port = SystemLink()
    try:
        port.relink(link, target)
    except e:
        raise Error("relink raised: " + String(e))


def _relink_io_error(link: String, target: String) -> Bool:
    var port = SystemLink()
    try:
        port.relink(link, target)
    except e:
        return e.kind == PortErrorKind.IO
    return False


def _mac_tree(name: String) raises -> String:
    """The shape of a Mac: `<tmp>/private/var/lib/pk/svc/{1.4.0,1.3.0}` are
    real folders, `<tmp>/var` is a link to `private/var`, and
    `<tmp>/var/lib/pk/svc/current` holds the relative target `1.4.0`.
    Returns the scratch folder."""
    var tmp = _scratch(name)
    var svc = tmp + "/private/var/lib/pk/svc"
    _dir(svc + "/1.4.0")
    _dir(svc + "/1.3.0")
    _link("private/var", tmp + "/var")
    _link("1.4.0", tmp + "/var/lib/pk/svc/current")
    return tmp^


# --- reading a link ----------------------------------------------------------


def test_read_link_tells_absent_from_a_link_from_something_else() raises:
    var tmp = _scratch("link-read-link")
    var link = tmp + "/current"
    assert_equal(_read(link), "None")
    _link("releases/1", link)
    assert_equal(_read(link), "Some(releases/1)")
    var file = tmp + "/plain"
    _file(file, "x")
    assert_true(_read_fails(file))


def test_the_link_port_reads_the_target_and_calls_a_regular_file_an_io_error() raises:
    var tmp = _scratch("link-port-target")
    var link = tmp + "/current"
    assert_equal(_port_target(link), "None")
    _link("releases/2", link)
    assert_equal(_port_target(link), "Some(releases/2)")
    var file = tmp + "/plain"
    _file(file, "x")
    assert_true(_port_target_io_error(file))


# --- where a link points -----------------------------------------------------


def test_a_link_is_on_a_release_by_real_path_whatever_symlinked_directory_it_is_reached_through() raises:
    var tmp = _mac_tree("link-points-at-mac")
    var link = tmp + "/var/lib/pk/svc/current"
    var real = tmp + "/private/var/lib/pk/svc"
    var spelt = tmp + "/var/lib/pk/svc"
    assert_true(_points(link, real + "/1.4.0"))
    assert_true(_points(link, spelt + "/1.4.0"))
    # The link named by its real path too.
    assert_true(_points(real + "/current", spelt + "/1.4.0"))
    assert_false(_points(link, real + "/1.3.0"))
    assert_false(_points(link, spelt + "/1.3.0"))


def test_a_link_that_is_missing_or_dangling_or_a_release_that_is_missing_is_on_nothing() raises:
    var tmp = _mac_tree("link-points-at-missing")
    var svc = tmp + "/var/lib/pk/svc"
    var staged = tmp + "/private/var/lib/pk/svc/1.4.0"
    assert_false(_points(svc + "/absent", staged))
    _link("9.9.9", svc + "/dangling")
    assert_false(_points(svc + "/dangling", staged))
    # Both lead nowhere: still not the same directory.
    assert_false(_points(svc + "/dangling", svc + "/9.9.9"))
    assert_false(_points(svc + "/current", svc + "/2.0.0"))


def test_a_link_that_cannot_be_read_or_a_path_that_cannot_be_resolved_is_an_io_error() raises:
    var tmp = _mac_tree("link-points-at-errors")
    var svc = tmp + "/var/lib/pk/svc"
    var staged = svc + "/1.4.0"
    var file = svc + "/plain"
    _file(file, "x")
    assert_true(_points_io_error(file, staged))
    # The link's target leads through a regular file.
    _link("plain/x", svc + "/through-file")
    assert_true(_points_io_error(svc + "/through-file", staged))
    # The release path leads through a regular file.
    assert_true(_points_io_error(svc + "/current", file + "/x"))


def test_two_paths_are_one_directory_by_their_real_paths_and_absent_ones_are_not() raises:
    var tmp = _mac_tree("link-same-dir")
    var real = tmp + "/private/var/lib/pk/svc"
    var spelt = tmp + "/var/lib/pk/svc"
    assert_true(_same(real + "/1.4.0", spelt + "/1.4.0"))
    assert_true(_same(real + "/1.4.0", spelt + "/current"))
    assert_false(_same(real + "/1.4.0", spelt + "/1.3.0"))
    assert_false(_same(real + "/absent", real + "/1.4.0"))
    assert_false(_same(real + "/1.4.0", real + "/absent"))
    assert_false(_same(real + "/absent", spelt + "/absent"))
    var file = real + "/plain"
    _file(file, "x")
    assert_true(_same_io_error(file + "/x", real + "/1.4.0"))
    assert_true(_same_io_error(real + "/1.4.0", file + "/x"))


def test_a_target_that_climbs_is_read_from_the_real_directory_of_the_link() raises:
    var root = _scratch("link-points-at-climb")
    _dir(root + "/private/y")
    _dir(root + "/private/var")
    _dir(root + "/y")
    _link("private/var", root + "/var")
    _link("../y", root + "/var/current")
    var link = root + "/var/current"
    assert_true(_points(link, root + "/private/y"))
    assert_false(_points(link, root + "/y"))


def test_a_link_in_a_missing_directory_leads_where_its_name_says() raises:
    var root = _scratch("link-leads-to-missing-dir")
    _dir(root + "/y")
    var link = root + "/nodir/current"
    var y = root + "/y"
    assert_true(_leads(link, y, y))
    assert_true(_leads(link, "../y", y))
    assert_false(_leads(link, "y", y))


def test_an_absolute_target_leads_to_its_own_directory() raises:
    var root = _mac_tree("link-leads-to-absolute")
    var link = root + "/var/lib/pk/svc/current"
    var release = root + "/private/var/lib/pk/svc/1.3.0"
    assert_true(_leads(link, release, release))
    assert_true(_leads(link, release, root + "/var/lib/pk/svc/1.3.0"))
    assert_false(_leads(link, release, root + "/private/var/lib/pk/svc/1.4.0"))


# --- real paths --------------------------------------------------------------


def test_the_real_path_follows_every_link_and_tells_absent_from_unresolvable() raises:
    var root = _mac_tree("link-real-path")
    assert_equal(
        _real_of(root + "/var/lib/pk/svc/current"),
        "Some(" + root + "/private/var/lib/pk/svc/1.4.0)",
    )
    assert_equal(_port_real(root + "/var"), "Some(" + root + "/private/var)")
    assert_equal(_real_of(root + "/nothing"), "None")
    _link("nowhere", root + "/dangling")
    assert_equal(_real_of(root + "/dangling"), "None")
    var file = root + "/plain"
    _file(file, "x")
    assert_true(_real_fails(file + "/x"))
    assert_true(_port_real_io_error(file + "/x"))
    assert_equal(_port_real(root + "/nothing"), "None")


# --- reading a target by name ------------------------------------------------


def test_a_link_target_is_resolved_by_name_from_the_links_directory() raises:
    var link = "/a/b/current"
    var targets = List[String]()
    var wants = List[String]()
    targets.append("1.4.0")
    wants.append("/a/b/1.4.0")
    targets.append("./1.4.0")
    wants.append("/a/b/1.4.0")
    targets.append("x/./y")
    wants.append("/a/b/x/y")
    targets.append("../1.4.0")
    wants.append("/a/1.4.0")
    targets.append("../../c/d")
    wants.append("/c/d")
    targets.append("x/../y")
    wants.append("/a/b/y")
    targets.append("/z/1.4.0")
    wants.append("/z/1.4.0")
    targets.append("1.4.0/")
    wants.append("/a/b/1.4.0")
    targets.append("../../../../up")
    wants.append("/up")
    for i in range(len(targets)):
        assert_equal(resolved(link, targets[i]), wants[i])
    # A link at the root is in the root.
    assert_equal(resolved("/current", "x"), "/x")
    # A link with no parent resolves from itself.
    assert_equal(resolved("/", "x"), "/x")
    # A bare name's folder is the empty path, as Rust's `Path::parent` says.
    assert_equal(resolved("current", "x"), "x")
    assert_equal(resolved("current", "../x"), "x")
    # Doubled and trailing slashes are not parts of the link's name.
    assert_equal(resolved("/a/b/current/", "x"), "/a/b/x")
    assert_equal(resolved("/a//b//current", "x"), "/a/b/x")
    assert_equal(resolved("./current", "x"), "./x")


# --- swapping the link -------------------------------------------------------


def test_relink_makes_the_link_and_repoints_it_without_leaving_the_new_name_behind() raises:
    var tmp = _scratch("link-relink")
    var link = tmp + "/current"
    _relink(link, "releases/1.0")
    assert_equal(_target_of(link), "Some(releases/1.0)")
    _relink(link, "releases/1.1")
    assert_equal(_target_of(link), "Some(releases/1.1)")
    var names = _names(tmp)
    assert_equal(len(names), 1)
    assert_true(_has(names, "current"))


def test_swapping_to_the_target_the_link_has_changes_nothing() raises:
    var tmp = _scratch("link-swap-same")
    var link = tmp + "/current"
    _swap(link, "a")
    # A directory at the .relink name would make any attempt to build a new
    # link fail: a swap that succeeds did not try.
    _dir(tmp + "/current.relink/inner")
    _file(tmp + "/current.relink/inner/keep", "x")
    _swap(link, "a")
    assert_equal(_target_of(link), "Some(a)")
    var names = _names(tmp)
    assert_equal(len(names), 2)
    assert_true(_has(names, "current"))
    assert_true(_has(names, "current.relink"))


def test_a_target_spelt_another_way_for_the_same_path_changes_nothing() raises:
    var tmp = _scratch("link-swap-same-path")
    var link = tmp + "/current"
    _swap(link, "/opt/rel/1")
    # As in the test above: a swap that tried to build a link would fail.
    _dir(tmp + "/current.relink/inner")
    _file(tmp + "/current.relink/inner/keep", "x")
    _swap(link, "/opt/rel/1/")
    _swap(link, "/opt//rel/./1")
    assert_equal(_target_of(link), "Some(/opt/rel/1)")
    # Relative and absolute, or another part, is another path.
    assert_true(_swap_fails(link, "opt/rel/1"))
    assert_true(_swap_fails(link, "/opt/rel/2"))
    assert_true(_swap_fails(link, "/opt/rel/1/x"))
    assert_equal(_target_of(link), "Some(/opt/rel/1)")


def test_a_swap_replaces_a_leftover_of_an_interrupted_swap() raises:
    var tmp = _scratch("link-swap-leftover")
    var link = tmp + "/current"
    _swap(link, "old")
    _link("stale", tmp + "/current.relink")
    _swap(link, "new")
    assert_equal(_target_of(link), "Some(new)")
    var names = _names(tmp)
    assert_equal(len(names), 1)
    assert_true(_has(names, "current"))


def test_a_swap_that_cannot_clear_its_leftover_leaves_the_link_as_it_was() raises:
    var tmp = _scratch("link-swap-blocked")
    var link = tmp + "/current"
    _swap(link, "old")
    var leftover = tmp + "/current.relink"
    _dir(leftover)
    _file(leftover + "/keep", "x")
    assert_true(_swap_fails(link, "new"))
    assert_equal(_target_of(link), "Some(old)")
    assert_true(_relink_io_error(link, "new"))
    assert_equal(_target_of(link), "Some(old)")
    assert_equal(_text(leftover + "/keep"), "x")


def test_a_swap_never_replaces_something_that_is_not_a_link() raises:
    var tmp = _scratch("link-swap-nonlink")
    var file = tmp + "/current"
    _file(file, "a regular file")
    assert_true(_swap_fails(file, "new"))
    assert_equal(_text(file), "a regular file")
    var folder = tmp + "/releases"
    _dir(folder)
    assert_true(_relink_io_error(folder, "new"))
    assert_true(exists(folder))
    assert_equal(_read(folder + ".relink"), "None")
    assert_false(exists(tmp + "/releases.relink"))


def test_a_swap_into_a_missing_directory_is_an_error() raises:
    var tmp = _scratch("link-swap-no-parent")
    var link = tmp + "/missing/dir/link"
    assert_true(_swap_fails(link, "t"))
    assert_true(_relink_io_error(link, "t"))
    assert_equal(len(_names(tmp)), 0)


def test_a_link_with_a_bare_name_is_swapped_in_the_current_folder() raises:
    var tmp = _scratch("link-swap-bare-name")
    var here = _real(".")
    var path = tmp
    # SAFETY: `path` pins the NUL-terminated folder name for the synchronous call.
    var moved = external_call["chdir", Int32](path.as_c_string_slice().unsafe_ptr())
    assert_equal(Int(moved), 0)
    var swapped = _swap_fails("current", "t")
    # Read without raising: the working folder is put back before any assert.
    var after = String("unread")
    try:
        after = _read("current")
    except:
        pass
    var back = here
    # SAFETY: `back` pins the NUL-terminated folder name for the synchronous call.
    _ = external_call["chdir", Int32](back.as_c_string_slice().unsafe_ptr())
    assert_false(swapped)
    assert_equal(after, "Some(t)")
    assert_equal(_target_of(tmp + "/current"), "Some(t)")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
