//! kind design_index: a design doc that docs/index.md does not link is
//! refused, named by its path in the cell; a doc linked whole or at one of
//! its headings passes; a doc outside the index's directory is refused; no
//! doc at all checks nothing, so fails.

const std = @import("std");
const fx = @import("fixture.zig");

const index =
    \\# Documentation index
    \\
    \\| Authority for | Doc |
    \\|---|---|
    \\| A | [design/a.md](design/a.md) |
    \\| B, at a heading | [design/b.md](design/b.md#scope) |
    \\
;

test "design_index: every design doc linked, whole or at a heading, passes" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const i = try f.write("stage/docs/index.md", index);
    try fx.expectPass(try f.run("design_index", "stage", &.{}, &.{ i, "docs", "docs/design/a.md", "docs/design/b.md" }), 2);
}

test "design_index: a design doc with no link from the index is refused by its path in the cell" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const i = try f.write("stage/docs/index.md", index);
    const r = try f.run("design_index", "stage", &.{}, &.{ i, "docs", "docs/design/a.md", "docs/design/new.md", "docs/design/b.md" });
    try std.testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"design_index: 1 finding line(s)\\n" ++
            "test//docs/design/new.md: no link to it from test//docs/index.md; add its row to both tables there, each in its sorted place\\n\"}}\n",
        r.json,
    );
    try std.testing.expectEqual(@as(usize, 3), r.checked);
}

test "design_index: a name that only starts like a linked one, or only appears as text, is not a link" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    // `design/a.md` is linked, but `design/a` is not; `design/c.md` is named in text, not as a link target.
    const i = try f.write("stage/docs/index.md", index ++ "See design/c.md and [design/a](design/a.md).\n");
    const r = try f.run("design_index", "stage", &.{}, &.{ i, "docs", "docs/design/a", "docs/design/c.md" });
    try std.testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"design_index: 2 finding line(s)\\n" ++
            "test//docs/design/a: no link to it from test//docs/index.md; add its row to both tables there, each in its sorted place\\n" ++
            "test//docs/design/c.md: no link to it from test//docs/index.md; add its row to both tables there, each in its sorted place\\n\"}}\n",
        r.json,
    );
}

test "design_index: a doc outside the index's directory is refused" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const i = try f.write("stage/docs/index.md", index);
    const r = try f.run("design_index", "stage", &.{}, &.{ i, "docs", "other/design/a.md" });
    try std.testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"design_index: 1 finding line(s)\\n" ++
            "test//other/design/a.md: not under docs/, the directory of test//docs/index.md\\n\"}}\n",
        r.json,
    );
}

test "design_index: no design doc checks nothing, so fails" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    const i = try f.write("stage/docs/index.md", index);
    const r = try f.run("design_index", "stage", &.{}, &.{ i, "docs" });
    try std.testing.expect(r.failed());
    try std.testing.expectEqual(@as(usize, 0), r.checked);
}

test "design_index: too few arguments is a usage error" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    try std.testing.expectError(error.Usage, f.run("design_index", "stage", &.{}, &.{"docs/index.md"}));
}
