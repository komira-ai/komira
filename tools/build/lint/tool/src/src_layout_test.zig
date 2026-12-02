//! kind src_layout: a test-only package outside src/tests, an unshipped
//! test library, a module map out of step with the packages, and a map
//! table whose rows are not in name order are refused.

const std = @import("std");
const fx = @import("fixture.zig");

const map =
    \\# Architecture
    \\
    \\| [`komira_a`](../src/komira_a/) | a |
    \\| [`komira_x_e2e`](../src/tests/e2e/komira_x_e2e/) | e2e |
    \\| [`test_kit`](../src/test_kit) | the shipped kit |
    \\
;

test "src_layout: a clean layout and map pass" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const m = try f.write("stage/docs/architecture.md", map);
    const r = try f.run("src_layout", "stage", &.{}, &.{ "src", "test_kit", "komira//", m, "src/komira_a", "src/test_kit", "src/tests/e2e/komira_x_e2e", "tools/other" });
    try fx.expectPass(r, 3);
}

test "src_layout: an e2e package directly under src/ is refused" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const r = try f.run("src_layout", "stage", &.{}, &.{ "src", "-", "komira//", "-", "src/komira_a", "src/komira_foo_e2e" });
    try fx.expectFinding(r, "komira//src/komira_foo_e2e: a test-only package directly under src/, which holds what komira ships; move it to src/tests/e2e/komira_foo_e2e");
}

test "src_layout: misplaced and unshipped packages are refused" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const r = try f.run("src_layout", "stage", &.{}, &.{ "src", "test_gone", "komira//", "-", "src/test_kit", "src/tests/helpers/komira_w_e2e", "src/tests/bench/komira_y", "src/komira_a/inner" });
    try fx.expectFinding(r, "komira//src/test_kit: a test library directly under src/ that `shipped` does not name");
    try fx.expectFinding(r, "this one belongs in src/tests/e2e/komira_w_e2e");
    try fx.expectFinding(r, "komira//src/tests/bench/komira_y: src/tests holds packages only at src/tests/<kind>/<name>");
    try fx.expectFinding(r, "komira//src/komira_a/inner: a package is src/<name>");
    try fx.expectFinding(r, "shipped names test_gone, which is no package directly under src/; delete it");
}

test "src_layout: a package with no row, a stale, second or misnamed row are refused" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const m = try f.write("stage/map.md", map ++ "| [`komira_b`](../src/komira_a) | again |\n");
    const r = try f.run("src_layout", "stage", &.{}, &.{ "src", "test_kit", "komira//", m, "src/test_kit", "src/tests/e2e/komira_x_e2e", "src/komira_new" });
    try fx.expectFinding(r, "komira//src/komira_new: no row in");
    try fx.expectFinding(r, "map.md:3: a row for src/komira_a, which is no package");
    try fx.expectFinding(r, "map.md:6: a second row for src/komira_a (the first is line 3)");
    const m2 = try f.write("stage/map2.md", "| [`komira_b`](src/komira_a) |\n");
    try fx.expectFinding(try f.run("src_layout", "stage", &.{}, &.{ "src", "-", "komira//", m2, "src/komira_a" }), "map2.md:1: the row names komira_b but links src/komira_a; name it komira_a");
}

test "src_layout: the rows of each table are in name order, byte by byte; another line ends a table" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const pkgs = [_][]const u8{ "src", "-", "komira//", "", "src/jose", "src/jose_x", "src/secret_env", "src/secrets", "src/zeta" };
    // A name before a longer one it starts, `_` before a letter, and a later table (after a
    // blank line, or under its own header) that starts again from the top.
    const sorted =
        \\| [`zeta`](../src/zeta/) | z |
        \\
        \\| [`jose`](../src/jose/) | j |
        \\| [`jose_x`](../src/jose_x/) | jx |
        \\| module | what it is |
        \\|---|---|
        \\| [`secret_env`](../src/secret_env/) | se |
        \\| [`secrets`](../src/secrets/) | s |
        \\
    ;
    var args = pkgs;
    args[3] = try f.write("stage/sorted.md", sorted);
    try fx.expectPass(try f.run("src_layout", "stage", &.{}, &args), 5);
    const unsorted =
        \\| [`jose_x`](../src/jose_x/) | jx |
        \\| [`jose`](../src/jose/) | j |
        \\| [`zeta`](../src/zeta/) | z |
        \\| [`secrets`](../src/secrets/) | s |
        \\| [`secret_env`](../src/secret_env/) | se |
        \\
    ;
    args[3] = try f.write("stage/unsorted.md", unsorted);
    const r = try f.run("src_layout", "stage", &.{}, &args);
    try fx.expectFinding(r, "unsorted.md:2: the row of jose follows jose_x; the rows of a table are in name order, so put it before that row");
    try fx.expectFinding(r, "unsorted.md:4: the row of secrets follows zeta; the rows of a table are in name order, so put it before that row");
    try fx.expectFinding(r, "unsorted.md:5: the row of secret_env follows secrets; the rows of a table are in name order, so put it before that row");
    // A row appended at a table's end, the way a change used to add one, is refused.
    args[3] = try f.write("stage/appended.md", sorted ++ "| [`aardvark`](../src/aardvark/) | a |\n");
    var with_new: [pkgs.len + 1][]const u8 = undefined;
    @memcpy(with_new[0..args.len], &args);
    with_new[args.len] = "src/aardvark";
    try fx.expectFinding(try f.run("src_layout", "stage", &.{}, &with_new), "appended.md:9: the row of aardvark follows secrets; the rows of a table are in name order, so put it before that row");
}

test "src_layout: no package under src checks nothing, so fails" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const r = try f.run("src_layout", "stage", &.{}, &.{ "src", "-", "komira//", "-", "tools/x" });
    try std.testing.expect(r.failed());
}
