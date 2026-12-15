//! The report `docblocks run` writes for one page, read (buildrules, tools/docs/README.md, "The report"): one JSON object with the
//! page, its counts, a row per block and the refusals of the page. Only what the comparison needs is kept; any other key is
//! ignored, so a report that gains a key still reads. Pure: no I/O.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// One block of the page as docblocks ran it.
pub const Row = struct {
    /// The page line of the block's opening fence, from 1.
    line: usize,
    /// The block's language: the first word of its info string.
    lang: []const u8,
    /// What happened: `ran`, `hang`, `output-too-big`, `signal`, `oom`, `refused`, `ignored`, `written`, `shown`, `checked` or
    /// `skipped`.
    class: []const u8,
    /// The block was compiled or checked and not run (`no_run`).
    no_run: bool = false,
    /// Why the row failed; present exactly when it failed.
    diff: ?[]const u8 = null,
};

/// A refusal of the page (a fence or hidden-line fault, or one of docs.toml): no block of the page ran.
pub const Refusal = struct {
    file: []const u8,
    line: usize,
    code: []const u8,
    message: []const u8,
};

pub const Report = struct {
    page: []const u8,
    rows: []const Row = &.{},
    refusals: []const Refusal = &.{},
};

pub const Error = Allocator.Error || error{Malformed};

/// The report `text` holds, or `error.Malformed` when it is not a report.
pub fn parse(alloc: Allocator, text: []const u8) Error!Report {
    return std.json.parseFromSliceLeaky(Report, alloc, text, .{ .ignore_unknown_fields = true }) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Malformed,
    };
}
