from std.testing import assert_equal, assert_true

from covcheck.text import bytes_less, render_bp_or_na, sort_strings, split_lines, truncate_utf8
from covcheck.paths import MAPPED, OUTSIDE, UNMAPPED, RepoFiles, is_test_source, map_path, package_of, parse_repo_files, repo_files_of

# From a report path to a repository file, in the documented order, with the
# path forms kcov really writes; and a file's package.


def _repo() -> RepoFiles:
    var l = List[String]()
    l.append("BUCK")
    l.append("README.md")
    l.append("src/retry/BUCK")
    l.append("src/retry/policy.mojo")
    l.append("src/retry/tests/test_decide.mojo")
    l.append("src/retry/inner/deep/x.mojo")
    l.append("src/other/BUCK")
    l.append("src/other/sub/BUCK")
    l.append("src/other/sub/y.mojo")
    l.append("tools/script.mojo")
    return repo_files_of(l)


def _no_prefixes() -> List[String]:
    return List[String]()


def _check(raw: String, pkgdir: String, prefixes: List[String], kind: Int, path: String) raises:
    var m = map_path(raw, pkgdir, prefixes, _repo())
    assert_equal(m.kind, kind, raw)
    assert_equal(m.path, path, raw)


def test_strip_prefix() raises:
    var p = List[String]()
    p.append("/worker/build/0123456789abcdef/root")
    _check(String("/worker/build/0123456789abcdef/root/src/retry/policy.mojo"), String(""), p, MAPPED, String("src/retry/policy.mojo"))


def test_longest_prefix_wins() raises:
    # With the shorter prefix the rest would be `checkout/src/...`, which is
    # outside; only the longer one maps it.
    var q = List[String]()
    q.append("/w")
    q.append("/w/checkout")
    _check(String("/w/checkout/src/retry/policy.mojo"), String(""), q, MAPPED, String("src/retry/policy.mojo"))
    var r = List[String]()
    r.append("/w/checkout/")
    r.append("/w")
    _check(String("/w/checkout/src/retry/policy.mojo"), String(""), r, MAPPED, String("src/retry/policy.mojo"))


def test_prefix_matches_only_at_a_segment_boundary() raises:
    var p = List[String]()
    p.append("/w/check")
    _check(String("/w/checkout/src/retry/policy.mojo"), String(""), p, OUTSIDE, String("/w/checkout/src/retry/policy.mojo"))


def test_buck_out_rewrite_real_kcov_form() raises:
    _check(
        String("buck-out/v2/art/komira/src/retry/__komira_retry__/fedcba9876543210/src/retry/policy.mojo"),
        String(""), _no_prefixes(), MAPPED, String("src/retry/policy.mojo"),
    )
    # Absolute, under the sandbox root, with no strip prefix given.
    _check(
        String("/worker/build/0123456789abcdef/root/buck-out/v2/art/komira/src/retry/__komira_retry__/fedcba9876543210/src/retry/policy.mojo"),
        String(""), _no_prefixes(), MAPPED, String("src/retry/policy.mojo"),
    )


def test_buck_out_needs_sixteen_hex_digits() raises:
    # 15 hex digits is not a content hash: no rewrite, and buck-out is not a
    # repository directory, so the path is outside.
    _check(
        String("buck-out/v2/art/komira/src/retry/__komira_retry__/fedcba987654321/src/retry/policy.mojo"),
        String(""), _no_prefixes(), OUTSIDE,
        String("buck-out/v2/art/komira/src/retry/__komira_retry__/fedcba987654321/src/retry/policy.mojo"),
    )


def test_relative_repo_path() raises:
    _check(String("src/retry/policy.mojo"), String(""), _no_prefixes(), MAPPED, String("src/retry/policy.mojo"))
    _check(String("./tools/script.mojo"), String(""), _no_prefixes(), MAPPED, String("tools/script.mojo"))


def test_pkgdir_resolves_kcov_test_paths() raises:
    _check(String("tests/test_decide.mojo"), String("src/retry"), _no_prefixes(), MAPPED, String("src/retry/tests/test_decide.mojo"))


def test_pkgdir_missing_file_is_unmapped() raises:
    _check(String("tests/test_gone.mojo"), String("src/retry"), _no_prefixes(), UNMAPPED, String("src/retry/tests/test_gone.mojo"))


def test_pkgdir_missing_one_segment_file_is_unmapped() raises:
    # A source directly in the package (no `/`) that is not a repository
    # file: unmapped, never set aside as outside.
    _check(String("gone.mojo"), String("src/retry"), _no_prefixes(), UNMAPPED, String("src/retry/gone.mojo"))
    _check(String("policy.mojo"), String("src/retry"), _no_prefixes(), MAPPED, String("src/retry/policy.mojo"))
    # Without PKGDIR a bare name names no repository directory: outside.
    _check(String("gone.mojo"), String(""), _no_prefixes(), OUTSIDE, String("gone.mojo"))


def test_without_pkgdir_a_package_relative_path_is_outside() raises:
    # `tests` is not a top-level directory of the repository.
    _check(String("tests/test_decide.mojo"), String(""), _no_prefixes(), OUTSIDE, String("tests/test_decide.mojo"))


def test_repo_directory_but_no_file_is_unmapped() raises:
    _check(String("src/retry/gone.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/gone.mojo"))
    _check(
        String("buck-out/v2/art/komira/src/retry/__komira_retry__/fedcba9876543210/src/retry/gone.mojo"),
        String(""), _no_prefixes(), UNMAPPED, String("src/retry/gone.mojo"),
    )


def test_a_package_generated_library_is_a_build_output() raises:
    # A generated library's sources are written by the build into `<package>/generated/<name>/`
    # (tools/build/gen/defs.bzl), where the checkout has no file: not in the repository, so
    # outside, at any depth below the library's directory, in a nested package too, and as a
    # Buck2 output copy or a PKGDIR-relative path.
    _check(String("src/retry/generated/retry/policy.mojo"), String(""), _no_prefixes(), OUTSIDE, String("src/retry/generated/retry/policy.mojo"))
    _check(String("src/retry/generated/retry/_parts/a.mojo"), String(""), _no_prefixes(), OUTSIDE, String("src/retry/generated/retry/_parts/a.mojo"))
    _check(String("src/other/sub/generated/s/y.mojo"), String(""), _no_prefixes(), OUTSIDE, String("src/other/sub/generated/s/y.mojo"))
    _check(
        String("buck-out/v2/art/komira/src/retry/__lib__/fedcba9876543210/src/retry/generated/retry/policy.mojo"),
        String(""), _no_prefixes(), OUTSIDE, String("src/retry/generated/retry/policy.mojo"),
    )
    _check(String("generated/retry/policy.mojo"), String("src/retry"), _no_prefixes(), OUTSIDE, String("src/retry/generated/retry/policy.mojo"))
    # The top directory holds a BUCK file here: its generated directory is one too.
    _check(String("generated/top/a.mojo"), String(""), _no_prefixes(), OUTSIDE, String("generated/top/a.mojo"))


def test_a_committed_file_under_generated_is_still_mapped() raises:
    # The repository's own file comes first: a committed file in a generated directory (which
    # tools/build/gen refuses) is measured as any file is, not set aside by its path.
    var l = List[String]()
    l.append("src/retry/BUCK")
    l.append("src/retry/generated/retry/kept.mojo")
    var m = map_path(String("src/retry/generated/retry/kept.mojo"), String(""), _no_prefixes(), repo_files_of(l))
    assert_equal(m.kind, MAPPED)
    assert_equal(m.path, "src/retry/generated/retry/kept.mojo")


def test_near_misses_of_a_generated_library_stay_unmapped() raises:
    # A misspelt directory.
    _check(String("src/retry/generatd/retry/policy.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/generatd/retry/policy.mojo"))
    # A directory only named like it.
    _check(String("src/retry/generated_x/retry/policy.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/generated_x/retry/policy.mojo"))
    # A file directly in `generated/`, in no library's directory.
    _check(String("src/retry/generated/policy.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/generated/policy.mojo"))
    # An empty library name.
    _check(String("src/retry/generated//policy.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/generated//policy.mojo"))
    # The library's directory itself, no file in it.
    _check(String("src/retry/generated/retry/"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/generated/retry/"))
    # `generated` in a directory of the package that is no package (no BUCK file).
    _check(String("src/retry/inner/generated/i/x.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/inner/generated/i/x.mojo"))
    # `generated` in a package that does not exist.
    _check(String("src/gone/generated/gone/x.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/gone/generated/gone/x.mojo"))
    # A deleted hand-written file beside the generated directory.
    _check(String("src/retry/gone.mojo"), String(""), _no_prefixes(), UNMAPPED, String("src/retry/gone.mojo"))


def test_stdlib_relative_is_outside() raises:
    _check(String("oss/modular/mojo/stdlib/std/collections/list.mojo"), String(""), _no_prefixes(), OUTSIDE, String("oss/modular/mojo/stdlib/std/collections/list.mojo"))
    _check(String("oss/modular/mojo/stdlib/std/collections/list.mojo"), String("src/retry"), _no_prefixes(), OUTSIDE, String("oss/modular/mojo/stdlib/std/collections/list.mojo"))


def test_absolute_without_prefix_is_outside() raises:
    _check(String("/opt/mojo/lib/std/builtin.mojo"), String(""), _no_prefixes(), OUTSIDE, String("/opt/mojo/lib/std/builtin.mojo"))


def test_package_is_nearest_buck() raises:
    var r = _repo()
    assert_equal(package_of(String("src/retry/policy.mojo"), r), "src/retry")
    assert_equal(package_of(String("src/retry/inner/deep/x.mojo"), r), "src/retry")
    assert_equal(package_of(String("src/other/sub/y.mojo"), r), "src/other/sub")
    assert_equal(package_of(String("tools/script.mojo"), r), "(root)")


def test_no_buck_anywhere_is_an_error() raises:
    var l = List[String]()
    l.append("src/a/x.mojo")
    var raised = False
    try:
        _ = package_of(String("src/a/x.mojo"), repo_files_of(l))
    except e:
        raised = True
        assert_true(String(e).find("no BUCK file").or_else(-1) >= 0)
    assert_true(raised)


def test_test_sources() raises:
    assert_true(is_test_source(String("src/retry/tests/test_decide.mojo"), String("src/retry")))
    assert_true(not is_test_source(String("src/retry/policy.mojo"), String("src/retry")))
    assert_true(not is_test_source(String("src/retry/inner/tests/x.mojo"), String("src/retry")))


def _bytes(s: String) -> List[UInt8]:
    """`s` with every `|` a NUL byte."""
    var out = List[UInt8]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(UInt8(0) if b[i] == UInt8(124) else b[i])
    return out^


def test_ls_files_z() raises:
    var r = parse_repo_files(_bytes(String("BUCK|src/a b/x.mojo|")), String("files"))
    assert_true(r.has_file(String("src/a b/x.mojo")))
    assert_true(r.has_dir(String("src/a b")))
    assert_true(r.has_buck(String("(root)")))
    var raised = False
    try:
        _ = parse_repo_files(_bytes(String("BUCK\nsrc/x")), String("files"))
    except:
        raised = True
    assert_true(raised)


def test_prefixes_that_do_not_match_are_passed_over() raises:
    # An empty prefix and one the path does not start with are skipped; the
    # one that matches still strips.
    var p = List[String]()
    p.append("")
    p.append("/zzz")
    p.append("/w")
    _check(String("/w/src/retry/policy.mojo"), String(""), p, MAPPED, String("src/retry/policy.mojo"))


def test_buck_out_hash_must_be_all_hex() raises:
    # 16 characters, but `g` is not a hex digit: no rewrite.
    var raw = String("buck-out/v2/art/komira/src/retry/__komira_retry__/fedcba987654321g/src/retry/policy.mojo")
    _check(raw, String(""), _no_prefixes(), OUTSIDE, raw)


def test_byte_order_puts_a_prefix_first() raises:
    assert_true(bytes_less(String("a"), String("ab")))
    assert_true(not bytes_less(String("ab"), String("a")))
    assert_true(not bytes_less(String("ab"), String("ab")))
    var xs = List[String]()
    xs.append("ab")
    xs.append("b")
    xs.append("a")
    sort_strings(xs)
    assert_equal(xs[0], "a")
    assert_equal(xs[1], "ab")
    assert_equal(xs[2], "b")


def test_a_last_line_without_a_line_end_is_kept() raises:
    var ls = split_lines(String("one\ntwo"))
    assert_equal(len(ls), 2)
    assert_equal(ls[0], "one")
    assert_equal(ls[1], "two")


def test_rendering_helpers() raises:
    assert_equal(render_bp_or_na(-1), "n/a")
    assert_equal(render_bp_or_na(9905), "99.05%")
    assert_equal(truncate_utf8(String("abc"), 3), "abc")
    assert_equal(truncate_utf8(String("abcdef"), 3), "abc")
    # The cut at byte 2 would fall inside the 2-byte sequence at bytes 1-2.
    assert_equal(truncate_utf8(String("aéz"), 2), "a")
    assert_equal(truncate_utf8(String("aéz"), 3), "aé")


def main() raises:
    test_strip_prefix()
    test_longest_prefix_wins()
    test_prefix_matches_only_at_a_segment_boundary()
    test_buck_out_rewrite_real_kcov_form()
    test_buck_out_needs_sixteen_hex_digits()
    test_relative_repo_path()
    test_pkgdir_resolves_kcov_test_paths()
    test_pkgdir_missing_file_is_unmapped()
    test_pkgdir_missing_one_segment_file_is_unmapped()
    test_without_pkgdir_a_package_relative_path_is_outside()
    test_repo_directory_but_no_file_is_unmapped()
    test_a_package_generated_library_is_a_build_output()
    test_a_committed_file_under_generated_is_still_mapped()
    test_near_misses_of_a_generated_library_stay_unmapped()
    test_stdlib_relative_is_outside()
    test_absolute_without_prefix_is_outside()
    test_package_is_nearest_buck()
    test_no_buck_anywhere_is_an_error()
    test_test_sources()
    test_ls_files_z()
    test_prefixes_that_do_not_match_are_passed_over()
    test_buck_out_hash_must_be_all_hex()
    test_byte_order_puts_a_prefix_first()
    test_a_last_line_without_a_line_end_is_kept()
    test_rendering_helpers()
    print("test_paths: PASS")
