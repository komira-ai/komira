# =============================================================================
# fuse/tests/test_helper_integration.mojo — the mount helper's runs, with
# programs every job has standing in for `fusermount3`: `true` (exits 0 and
# passes nothing), `false` (exits 1, writes nothing) and `sh` (refuses the
# options `fusermount3` takes, on stderr).
# =============================================================================
#
# An integration target: it runs those programs, found on PATH as
# `fusermount3` is. A test whose program is not on PATH says so and does not
# run. The cases follow `crates/tsfuse/tests/mount_integration.rs` (SHA-256
# 49c7c89d956091d2f96932eff8ba7eedc16b2d9f2ce2ff06c7efb9968844af92) of
# komira-ai/tierstore. Each test holds that:
#   * a helper that exits 0 and passes no descriptor is refused
#     `NO_DESCRIPTOR`, naming the helper and the folder;
#   * a helper that exits non-zero is refused `HELPER` with its status and
#     what it wrote on stderr, trimmed; with nothing on stderr the message
#     ends at the status;
#   * `fusermount3 -u` that exits 0 is an unmount, lazy or not, and one that
#     exits non-zero is refused `HELPER`;
#   * `mount` falls back to the helper exactly when `mount(2)` answers
#     EPERM: as a user it reaches the helper, as root `mount(2)` refuses the
#     descriptor of a plain file with EINVAL and no helper runs.
# =============================================================================

from std.os import makedirs
from std.testing import TestSuite, assert_equal, assert_true

from fuse import Mount, MountMethod, MountOptions, MountRefusal, Mounter
from runtime_paths import test_tmpdir


def _scratch(name: String) raises -> String:
    var path = test_tmpdir() + "/" + name
    makedirs(path, exist_ok=True)
    return path^


def _options() -> MountOptions:
    var o = MountOptions.tree("fuse-test")
    o.allow_other = False
    return o^


def _with_helper(dir: String, helper: String) -> Mounter:
    return Mounter(
        device=dir + "/absent/fuse",
        fusermount=helper,
        connections=dir + "/connections",
    )


def _absent(e_refusal: MountRefusal, e_errno: Int32, helper: String) -> Bool:
    """Whether the helper is not on PATH: then the test says so and stops."""
    if e_refusal == MountRefusal.SPAWN and e_errno == 2:
        print("skipped: " + helper + " is not on PATH")
        return True
    return False


def test_a_helper_that_passes_no_descriptor_is_refused() raises:
    var dir = _scratch("helper-true")
    var mp = _scratch("helper-true/mnt")
    var got = String()
    try:
        _ = _with_helper(dir, "true").mount_fusermount(mp, _options())
    except e:
        if _absent(e.refusal, e.errno, "true"):
            return
        assert_true(e.refusal == MountRefusal.NO_DESCRIPTOR)
        assert_equal(e.errno, 0)
        got = e.message
    assert_equal(got, "true mounted " + mp + " and passed no FUSE descriptor")


def test_a_helper_that_fails_quietly_is_refused_with_its_status() raises:
    var dir = _scratch("helper-false")
    var mp = _scratch("helper-false/mnt")
    var got = String()
    try:
        _ = _with_helper(dir, "false").mount_fusermount(mp, _options())
    except e:
        if _absent(e.refusal, e.errno, "false"):
            return
        assert_true(e.refusal == MountRefusal.HELPER)
        got = e.message
    assert_equal(got, "false for " + mp + " failed (exit status 1)")


def test_a_helper_that_fails_is_refused_with_its_stderr() raises:
    # `ls -o ro,nosuid,... -- <mp>` fails, and says why on stderr.
    var dir = _scratch("helper-ls")
    var mp = _scratch("helper-ls/mnt")
    var got = String()
    try:
        _ = _with_helper(dir, "ls").mount_fusermount(mp, _options())
    except e:
        if _absent(e.refusal, e.errno, "ls"):
            return
        got = String(e.refusal) + " " + String(e.errno) + ": " + e.message
    assert_true(got.startswith("HELPER 0: ls for " + mp + " failed (exit status "), got)
    assert_true(got.find("(exit status 0)").or_else(-1) < 0, got)
    # What it wrote on stderr, after the status, trimmed: it names itself.
    var stderr = String(got[byte = got.find("): ").or_else(-1) + 3 :])
    assert_true(stderr.startswith("ls"), got)
    assert_equal(stderr, String(stderr.strip()))


def test_the_helpers_unmount_answers_with_its_exit() raises:
    var dir = _scratch("helper-unmount")
    var mp = _scratch("helper-unmount/mnt")
    for lazy in range(2):
        try:
            Mount.adopt(mp, MountMethod.FUSERMOUNT, _with_helper(dir, "true")).unmount(
                lazy=lazy == 1
            )
        except e:
            if _absent(e.refusal, e.errno, "true"):
                return
            raise Error("unmount through true: " + String(e))
    var got = String()
    try:
        Mount.adopt(mp, MountMethod.FUSERMOUNT, _with_helper(dir, "false")).unmount(
            lazy=False
        )
    except e:
        if _absent(e.refusal, e.errno, "false"):
            return
        assert_true(e.refusal == MountRefusal.HELPER)
        got = e.message
    assert_equal(got, "false for " + mp + " failed (exit status 1)")


def test_mount_falls_back_to_the_helper_only_when_mount_2_answers_eperm() raises:
    var dir = _scratch("helper-fallback")
    var mp = _scratch("helper-fallback/mnt")
    var device = dir + "/not-a-device"
    with open(device, "w") as f:
        f.write("")
    var tools = Mounter(
        device=device, fusermount="true", connections=dir + "/connections"
    )
    var got = String()
    try:
        _ = tools.mount(mp, _options())
    except e:
        if _absent(e.refusal, e.errno, "true"):
            return
        got = String(e.refusal) + " " + String(e.errno) + ": " + e.message
    var as_user = "NO_DESCRIPTOR 0: true mounted " + mp + " and passed no FUSE descriptor"
    var as_root = "SYSCALL 22: mount(2) of FUSE at " + mp + " failed: EINVAL (errno 22)"
    assert_true(got == as_user or got == as_root, got)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
