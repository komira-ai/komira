//! analysis_refusals_readme: the README examples' refusals
//! (tools/build/mojo/readme.bzl): a library whose base has no README has no
//! `[readme]` sub-target, and the `readme` keyword is refused at load when it
//! is True without a README.md or not a bool, and `readme_data` is refused
//! without a README and in a package with a mopm.toml
//! (`-c readme_keyword.case=...` selects the case). Catches the bool check
//! removed.
const std = @import("std");
const lib = @import("lib/lib.zig");

const ROWS = [_]lib.Row{
    .{
        .name = "readme_data_published",
        .target = "tests//negative/readme_examples/readme_data_published:kw",
        .text = "kw: `readme_data` lists files of the repository, and //negative/readme_examples/readme_data_published holds a mopm.toml: the release runs this README against the installed package, where they are not",
        .cfg = &.{ "readme_keyword.case=data_published" },
    },
    .{
        .name = "readme_data_readme_false",
        .target = "tests//negative/readme_examples/readme_keyword:kw",
        .text = "kw: `readme_data` lists the files a README's examples run with, and `readme = False` takes no README",
        .cfg = &.{ "readme_keyword.case=data_readme_false" },
    },
    .{
        .name = "readme_data_without_readme",
        .target = "tests//negative/readme_examples/readme_keyword:kw",
        .text = "kw: `readme_data` lists the files a README's examples run with, and //negative/readme_examples/readme_keyword holds no README.md",
        .cfg = &.{ "readme_keyword.case=data_without_readme" },
    },
    .{
        .name = "readme_owner_base_no_readme",
        .target = "tests//functional/readme_examples/owner:owner_base[tests][readme]",
        .text = "requested sub target named `readme` of target `tests//functional/readme_examples/owner:owner_base[tests][readme] (",
        .also = &.{ "` is not available. Available subtargets are: `[]`" },
    },
    .{
        .name = "readme_keyword_true_without_readme",
        .target = "tests//negative/readme_examples/readme_keyword:kw",
        .text = "kw: `readme = True` and //negative/readme_examples/readme_keyword holds no README.md",
        .cfg = &.{ "readme_keyword.case=true_without_readme" },
    },
    .{
        .name = "readme_keyword_not_bool",
        .target = "tests//negative/readme_examples/readme_keyword:kw",
        .text = "kw: `readme` takes True, False or nothing (the package's README.md, if any), not \"README.md\"",
        .cfg = &.{ "readme_keyword.case=not_bool" },
    },
};

fn body(c: *lib.Ctx) !void {
    try c.refusals(&ROWS);
}

pub fn main() u8 {
    return lib.main(body);
}
