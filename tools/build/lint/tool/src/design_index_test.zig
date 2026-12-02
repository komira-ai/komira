//! kind design_index: a design doc that no table row of docs/index.md links
//! is refused, named by its path in the cell; a doc linked whole or at one
//! of its headings passes; a link in prose, in a code fence or in another
//! link form does not count; a doc outside the index's directory is refused;
//! no doc at all checks nothing, so fails.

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
            "test//docs/design/new.md: no table row of test//docs/index.md links it as ](design/new.md); add its row to both tables there, each in its sorted place\\n\"}}\n",
        r.json,
    );
    try std.testing.expectEqual(@as(usize, 3), r.checked);
}

test "design_index: a name that only starts like a linked one, prose, a code fence and other link forms are not a row's link" {
    var f = try fx.Fixture.init();
    defer f.deinit();
    // `design/a.md` is linked by a row, `design/a` is not; c.md is a link in prose; d.md is a row inside a
    // fence; e.md, g.md and h.md are rows in the `./`, angle-bracket and titled forms.
    const extra =
        \\See [c](design/c.md) and design/c.md.
        \\
        \\```
        \\| D | [design/d.md](design/d.md) |
        \\```
        \\| E | [e](./design/e.md) |
        \\| G | [g](<design/g.md>) |
        \\| H | [h](design/h.md "title") |
        \\
    ;
    const i = try f.write("stage/docs/index.md", index ++ extra);
    const r = try f.run("design_index", "stage", &.{}, &.{ i, "docs", "docs/design/a", "docs/design/c.md", "docs/design/d.md", "docs/design/e.md", "docs/design/g.md", "docs/design/h.md" });
    const tail = "; add its row to both tables there, each in its sorted place\\n";
    try std.testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"design_index: 6 finding line(s)\\n" ++
            "test//docs/design/a: no table row of test//docs/index.md links it as ](design/a)" ++ tail ++
            "test//docs/design/c.md: no table row of test//docs/index.md links it as ](design/c.md)" ++ tail ++
            "test//docs/design/d.md: no table row of test//docs/index.md links it as ](design/d.md)" ++ tail ++
            "test//docs/design/e.md: no table row of test//docs/index.md links it as ](design/e.md)" ++ tail ++
            "test//docs/design/g.md: no table row of test//docs/index.md links it as ](design/g.md)" ++ tail ++
            "test//docs/design/h.md: no table row of test//docs/index.md links it as ](design/h.md)" ++ tail ++
            "\"}}\n",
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
