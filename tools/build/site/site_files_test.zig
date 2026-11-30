//! The files of the site besides its pages: the set of paths, search.json,
//! llms.txt, sitemap.xml, robots.txt, CNAME, 404.html and the copies.

const std = @import("std");
const site = @import("site.zig");
const layout = @import("layout.zig");
const fixture = @import("fixture.zig");
const t = std.testing;

const Arena = std.heap.ArenaAllocator;
const has = fixture.has;

test "the site is exactly these files, in path order" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    const want = [_][]const u8{
        "404.html",
        "CNAME",
        "examples/group-by-column-and-sum/index.html",
        "examples/group-by-column-and-sum/index.md",
        "examples/index.html",
        "examples/index.md",
        "examples/read-csv-file/index.html",
        "examples/read-csv-file/index.md",
        "examples/write-table-csv-file/index.html",
        "examples/write-table-csv-file/index.md",
        "index.html",
        "index.md",
        "install/index.html",
        "install/index.md",
        "llms.txt",
        "performance/index.html",
        "performance/index.md",
        "reference/api/frame.html",
        "reference/api/io.html",
        "reference/api/pl.html",
        "reference/api/session.html",
        "reference/index.html",
        "releases/index.html",
        "releases/index.md",
        "robots.txt",
        "search.json",
        "site.css",
        "site.js",
        "sitemap.xml",
    };
    try t.expectEqual(want.len, r.files.len);
    for (want, r.files) |w, f| try t.expectEqualStrings(w, f.path);
}

test "search.json lists each example by its question, url and the words of its code, and each reference name by its name" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    try t.expectEqualStrings(
        "{\"examples\":[\n" ++
            "{\"question\":\"How do I read a CSV file?\",\"url\":\"/examples/read-csv-file/\",\"words\":\"and as csv df head import komira kpl pl read_csv scan_csv select session sql with\"},\n" ++
            "{\"question\":\"How do I group by a column and sum another column?\",\"url\":\"/examples/group-by-column-and-sum/\",\"words\":\"print\"},\n" ++
            "{\"question\":\"How do I write a table to a CSV file?\",\"url\":\"/examples/write-table-csv-file/\",\"words\":\"print\"}\n" ++
            "],\"reference\":[\n" ++
            "{\"name\":\"komira.DataFrame.head\",\"url\":\"/reference/api/frame.html#komira.DataFrame.head\"},\n" ++
            "{\"name\":\"komira.LazyFrame.head\",\"url\":\"/reference/api/frame.html#komira.LazyFrame.head\"},\n" ++
            "{\"name\":\"komira.Session\",\"url\":\"/reference/api/session.html#komira.Session\"},\n" ++
            "{\"name\":\"komira.Session.sql\",\"url\":\"/reference/api/session.html#komira.Session.sql\"},\n" ++
            "{\"name\":\"komira.pl.scan_csv\",\"url\":\"/reference/api/pl.html#komira.pl.scan_csv\"},\n" ++
            "{\"name\":\"komira.read_csv\",\"url\":\"/reference/api/io.html#komira.read_csv\"}\n" ++
            "]}\n",
        fixture.fileOf(r, "search.json"),
    );
}

test "llms.txt has the install line, then each task in rank order with its status and the link to its Markdown" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    try t.expectEqualStrings(
        "# komira\n\n> SQL and DataFrames over your files, from Python. No server. Install: `pip install komira` (Linux x86_64 and macOS arm64, CPython 3.11 to 3.14).\n\n## Examples\n\n" ++
            "- [How do I read a CSV file?](https://example.test/examples/read-csv-file/index.md): works\n" ++
            "- [How do I group by a column and sum another column?](https://example.test/examples/group-by-column-and-sum/index.md): works\n" ++
            "- [How do I write a table to a CSV file?](https://example.test/examples/write-table-csv-file/index.md): partial\n" ++
            "- How do I read nested JSON?: not yet, specified\n\n" ++
            "## Pages\n\n- [Install](https://example.test/install/index.md)\n- [Examples](https://example.test/examples/index.md)\n- [Performance](https://example.test/performance/index.md)\n- [Reference](https://example.test/reference/)\n- [Releases](https://example.test/releases/index.md)\n",
        fixture.fileOf(r, "llms.txt"),
    );
}

test "sitemap.xml has the absolute address of every page, robots.txt points at it and CNAME is one line" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    try t.expectEqualStrings(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n" ++
            "<url><loc>https://example.test/</loc></url>\n" ++
            "<url><loc>https://example.test/examples/</loc></url>\n" ++
            "<url><loc>https://example.test/examples/group-by-column-and-sum/</loc></url>\n" ++
            "<url><loc>https://example.test/examples/read-csv-file/</loc></url>\n" ++
            "<url><loc>https://example.test/examples/write-table-csv-file/</loc></url>\n" ++
            "<url><loc>https://example.test/install/</loc></url>\n" ++
            "<url><loc>https://example.test/performance/</loc></url>\n" ++
            "<url><loc>https://example.test/reference/</loc></url>\n" ++
            "<url><loc>https://example.test/releases/</loc></url>\n" ++
            "</urlset>\n",
        fixture.fileOf(r, "sitemap.xml"),
    );
    try t.expectEqualStrings("User-agent: *\nAllow: /\n\nSitemap: https://example.test/sitemap.xml\n", fixture.fileOf(r, "robots.txt"));
    try t.expectEqualStrings("example.test\n", fixture.fileOf(r, "CNAME"));
}

test "a trailing slash on the base URL changes nothing" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = try fixture.built(a, fixture.input());
    var in = fixture.input();
    in.base_url = "https://example.test/";
    const slashed = try fixture.built(a, in);
    try t.expectEqual(plain.files.len, slashed.files.len);
    for (plain.files, slashed.files) |p, s| {
        try t.expectEqualStrings(p.path, s.path);
        try t.expectEqualStrings(p.data, s.data);
    }
}

test "the script, the stylesheet and the reference are copied, and 404.html is a page with no Markdown twin" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const r = try fixture.built(arena.allocator(), fixture.input());
    try t.expectEqualStrings("console.log('site');\n", fixture.fileOf(r, "site.js"));
    try t.expectEqualStrings(layout.CSS, fixture.fileOf(r, "site.css"));
    try t.expectEqualStrings("session\n", fixture.fileOf(r, "reference/api/session.html"));
    try t.expectEqualStrings("<html>reference</html>\n", fixture.fileOf(r, "reference/index.html"));
    const nf = fixture.fileOf(r, "404.html");
    try has(nf, "<h1>Page not found</h1>");
    try has(nf, "<title>Page not found - komira</title>");
    try t.expect(!std.mem.containsAtLeast(u8, nf, 1, "text/markdown"));
    try t.expect(!std.mem.containsAtLeast(u8, nf, 1, "This page as Markdown"));
}

test "the stylesheet has a dark scheme and a rule for the copy button" {
    try has(layout.CSS, "@media (prefers-color-scheme: dark)");
    try has(layout.CSS, ".code button");
}

test "building twice gives the same files" {
    var arena = Arena.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const one = try fixture.built(a, fixture.input());
    const two = try fixture.built(a, fixture.input());
    try t.expectEqual(one.files.len, two.files.len);
    for (one.files, two.files) |x, y| {
        try t.expectEqualStrings(x.path, y.path);
        try t.expectEqualStrings(x.data, y.data);
    }
}

test "an allocation that fails ends the build with out of memory, whichever allocation it is" {
    // A fixed buffer makes the allocations of a build the same in every run.
    const memory = try t.allocator.alloc(u8, 64 << 20);
    defer t.allocator.free(memory);
    var fixed = std.heap.FixedBufferAllocator.init(memory);
    var counting = std.testing.FailingAllocator.init(fixed.allocator(), .{});
    _ = try fixture.built(counting.allocator(), fixture.input());
    const total = counting.alloc_index;
    try t.expect(total > 100);
    var at: usize = 0;
    while (at < total) : (at += total / 40 + 1) {
        fixed.reset();
        var failing = std.testing.FailingAllocator.init(fixed.allocator(), .{ .fail_index = at });
        try t.expectError(error.OutOfMemory, site.build(failing.allocator(), fixture.input()));
    }
}
