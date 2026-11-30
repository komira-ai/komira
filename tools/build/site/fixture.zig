//! A small site for the tests: a catalogue of four tasks (two with pages, a
//! partial one, a gap), their folders, the home, install and changelog text,
//! a names list and a reference. Test support: it holds no logic.

const site = @import("site.zig");
const sub = @import("subset.zig");

pub const CATALOGUE =
    \\[
    \\  {"rank": 1, "slug": "read-csv-file", "category": "Read", "question": "How do I read a CSV file?", "status": "works"},
    \\  {"rank": 2, "slug": "group-by-column-and-sum", "category": "Aggregate", "question": "How do I group by a column and sum another column?", "status": "works"},
    \\  {"rank": 3, "slug": "write-table-csv-file", "category": "Write", "question": "How do I write a table to a CSV file?", "status": "partial", "issues": ["komira-ai/komira#2374", "komira-ai/komira#2322"]},
    \\  {"rank": 4, "slug": "read-nested-json", "category": "Nested/JSON", "question": "How do I read nested JSON?", "status": "gap", "issues": ["komira-ai/komira#9"]}
    \\]
;

pub const READ_CSV_PAGE =
    \\# How do I read a CSV file?
    \\
    \\Call `komira.read_csv(path)`; to group it, see [grouping](../2-group-by-column-and-sum/page.md).
    \\
    \\<!-- include example.py -->
    \\```python
    \\import komira
    \\```
    \\
    \\Output:
    \\
    \\<!-- include expected_output.txt -->
    \\```text
    \\[{'a': 1}]
    \\```
    \\
    \\<!-- not-tested: a fragment, not a program -->
    \\```python
    \\df.head()
    \\```
    \\
    \\## Notes
    \\
    \\- A **strong** word, *emphasis*, _more_ and a [link](https://example.test/x?a=1&b=2).
    \\- A second item
    \\  that continues.
    \\
    \\## Related
    \\
    \\1. [How do I group?](../2-group-by-column-and-sum/page.md#notes)
    \\2. A task with no page yet
    \\
;

pub const READ_CSV_EXAMPLE =
    \\import komira
    \\import komira.pl as kpl
    \\
    \\with komira.Session() as s:
    \\    s.sql("select 1 < 2 and 'a&b'")
    \\df = komira.read_csv("a.csv")
    \\df.head()
    \\kpl.scan_csv("x")
    \\
;

pub const READ_CSV_OUTPUT = "[{'a': 1}]\n";

pub const GROUP_PAGE =
    \\# How do I group by a column and sum another column?
    \\
    \\Group with SQL.
    \\
    \\<!-- include example.py -->
    \\```python
    \\print(1)
    \\```
    \\
    \\<!-- include expected_output.txt -->
    \\```text
    \\1
    \\```
    \\
;

pub const WRITE_PAGE =
    \\# How do I write a table to a CSV file?
    \\
    \\Partly.
    \\
    \\<!-- include example.py -->
    \\```python
    \\print(2)
    \\```
    \\
    \\<!-- include expected_output.txt -->
    \\```text
    \\2
    \\```
    \\
;

const read_csv_files = [_]sub.File{
    .{ .name = "example.py", .data = READ_CSV_EXAMPLE },
    .{ .name = "expected_output.txt", .data = READ_CSV_OUTPUT },
    .{ .name = "page.md", .data = READ_CSV_PAGE },
};

const group_files = [_]sub.File{
    .{ .name = "example.py", .data = "print(1)\n" },
    .{ .name = "expected_output.txt", .data = "1\n" },
    .{ .name = "page.md", .data = GROUP_PAGE },
};

const write_files = [_]sub.File{
    .{ .name = "example.py", .data = "print(2)\n" },
    .{ .name = "expected_output.txt", .data = "2\n" },
    .{ .name = "page.md", .data = WRITE_PAGE },
};

pub const TASKS = [_]site.TaskDir{
    .{ .folder = "1-read-csv-file", .files = &read_csv_files },
    .{ .folder = "2-group-by-column-and-sum", .files = &group_files },
    .{ .folder = "3-write-table-csv-file", .files = &write_files },
};

pub const HOME =
    \\# SQL and DataFrames over your files, from Python. No server.
    \\
    \\Query CSV, JSON and Parquet files in-process.
    \\
    \\see-it-work: read-csv-file
    \\
    \\One program, and what it prints.
    \\
;

pub const INSTALL =
    \\# Install
    \\
    \\```sh
    \\pip install komira
    \\```
    \\
    \\see-it-work: read-csv-file
    \\
    \\| Platform | Python |
    \\| --- | --- |
    \\| Linux x86_64 | 3.11 to 3.14 |
    \\| macOS arm64 | 3.11 to 3.14 |
    \\
;

pub const CHANGELOG =
    \\# Changelog
    \\
    \\## 0.1.2
    \\
    \\- **A change.** Text with `code`.
    \\
;

pub const NAMES =
    "komira.Session\tapi/session.html#komira.Session\n" ++
    "komira.Session.sql\tapi/session.html#komira.Session.sql\n" ++
    "komira.read_csv\tapi/io.html#komira.read_csv\n" ++
    "komira.DataFrame.head\tapi/frame.html#komira.DataFrame.head\n" ++
    "komira.LazyFrame.head\tapi/frame.html#komira.LazyFrame.head\n" ++
    "komira.pl.scan_csv\tapi/pl.html#komira.pl.scan_csv\n";

pub const REFERENCE = [_]site.OutFile{
    .{ .path = "index.html", .data = "<html>reference</html>\n" },
    .{ .path = "api/session.html", .data = "session\n" },
    .{ .path = "api/io.html", .data = "io\n" },
    .{ .path = "api/frame.html", .data = "frame\n" },
    .{ .path = "api/pl.html", .data = "pl\n" },
};

pub fn input() site.Input {
    return .{
        .catalogue = CATALOGUE,
        .tasks = &TASKS,
        .home = HOME,
        .install = INSTALL,
        .changelog = CHANGELOG,
        .reference = &REFERENCE,
        .names = NAMES,
        .script = "console.log('site');\n",
        .base_url = "https://example.test",
        .cname = "example.test",
    };
}

/// The text of the file `path` of a build's result, or "" when it has none.
pub fn fileOf(r: site.Result, path: []const u8) []const u8 {
    for (r.files) |f| {
        if (@import("std").mem.eql(u8, f.path, path)) return f.data;
    }
    return "";
}

/// The result of building `in`, which must have no refusal.
pub fn built(a: @import("std").mem.Allocator, in: site.Input) !site.Result {
    const r = try site.build(a, in);
    if (r.refusals.len > 0) {
        for (r.refusals) |m| @import("std").debug.print("refused: {s}\n", .{m});
        return error.TestUnexpectedRefusal;
    }
    return r;
}

/// Fails, printing both, unless `needle` is in `haystack`.
pub fn has(haystack: []const u8, needle: []const u8) !void {
    if (@import("std").mem.indexOf(u8, haystack, needle) == null) {
        @import("std").debug.print("missing: {s}\n--- in:\n{s}\n", .{ needle, haystack });
        return error.TestExpectedContains;
    }
}
