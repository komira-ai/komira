//! The generated-file header has one form, written in two languages: `render` of
//! `src/header.rs` writes it into every file the Rust generators emit, and the two
//! Zig rule actions write it into the `__init__.mojo` files of the packages they
//! generate (`init_text` and `parts_init_text` of `tools/build/cloud/aws_act.zig`
//! and of `tools/build/mojo/tools/proto_gen.zig`). Each side holds its own text to
//! its own goldens; this test holds the two equal. The Rust constants are read from
//! `src/header.rs` itself and the Zig texts are the constants the actions write,
//! imported, so none of them is copied here and a change to one side alone fails.
//!
//! A header with no input pin is two lines (`render` with no pins):
//!
//!   # <GENERATED_TOKEN> by <generator> version <version>
//!   # <DO_NOT_EDIT> <generator>...
//!
//! The first line of a Zig text names its generator with the rule file after it
//! in parentheses, which the last line leaves out: the name the two lines share is
//! the text before ` (`. After it the last line goes on in words of its own
//! (which module pins the inputs), so it is held up to the name and the mark that
//! ends the name (`.`, `;` or a space, as `render`'s tails start).
const std = @import("std");
const aws_act = @import("aws_act_module");
const proto_gen = @import("proto_gen_module");
const t = std.testing;

const header_rs = @embedFile("src/header.rs");

/// The two lines `render` writes for a file with no input pin, as its source
/// spells them. The agreement below reads the header in this form, so a change
/// of the form in `render` fails here until the agreement reads the new one.
const first_line_format = "\"# {GENERATED_TOKEN} by {generator} version {version}\\n\"";
const last_line_format = "\"# {DO_NOT_EDIT} {generator}{tail}\\n\"";

const ConstError = error{
    /// `src` has no `pub const <name>: &str = "...";`.
    NoConstant,
    /// `src` defines `<name>` more than once.
    TwoConstants,
    /// The literal has an escape or no closing quote: it is not read as the
    /// text it stands for, so it is refused rather than misread.
    NotPlainLiteral,
};

/// The text of the one `pub const <name>: &str = "<text>";` of the Rust source
/// `src`. Only a literal with no escape is read.
fn rustConst(comptime name: []const u8, src: []const u8) ConstError![]const u8 {
    const key = "\npub const " ++ name ++ ": &str = \"";
    const at = std.mem.indexOf(u8, src, key) orelse return error.NoConstant;
    if (std.mem.indexOfPos(u8, src, at + key.len, key) != null) return error.TwoConstants;
    const start = at + key.len;
    const end = std.mem.indexOfPos(u8, src, start, "\";") orelse return error.NotPlainLiteral;
    const text = src[start..end];
    if (std.mem.indexOfAny(u8, text, "\\\"\n") != null) return error.NotPlainLiteral;
    return text;
}

/// The two constants of `header.rs` the header is made of.
const Rust = struct {
    token: []const u8,
    do_not_edit: []const u8,
};

const HeaderError = ConstError || error{
    /// `render` no longer writes one of the two lines in the form this test reads.
    RenderFormChanged,
};

fn rustHeader(src: []const u8) HeaderError!Rust {
    if (std.mem.count(u8, src, first_line_format) != 1) return error.RenderFormChanged;
    if (std.mem.count(u8, src, last_line_format) != 1) return error.RenderFormChanged;
    return .{
        .token = try rustConst("GENERATED_TOKEN", src),
        .do_not_edit = try rustConst("DO_NOT_EDIT", src),
    };
}

const Disagreement = error{
    /// The text does not end in a newline: `render` ends every line in one.
    NoFinalNewline,
    /// The text is not exactly a first and a last line.
    NotTwoLines,
    /// The first line is not `# <GENERATED_TOKEN> by <generator> version <version>`.
    FirstLine,
    /// The last line does not start `# <DO_NOT_EDIT> `.
    LastLine,
    /// The last line does not name, after `# <DO_NOT_EDIT> `, the generator the
    /// first line names.
    OtherGenerator,
};

/// Whether `text`, a header with no input pin, is in the form `render` writes
/// with the constants `rust`.
fn agree(a: std.mem.Allocator, rust: Rust, text: []const u8) (Disagreement || std.mem.Allocator.Error)!void {
    if (!std.mem.endsWith(u8, text, "\n")) return error.NoFinalNewline;
    var lines = std.mem.splitScalar(u8, text[0 .. text.len - 1], '\n');
    const first = lines.next().?;
    const last = lines.next() orelse return error.NotTwoLines;
    if (lines.next() != null) return error.NotTwoLines;

    const first_head = try std.fmt.allocPrint(a, "# {s} by ", .{rust.token});
    defer a.free(first_head);
    if (!std.mem.startsWith(u8, first, first_head)) return error.FirstLine;
    const v = std.mem.lastIndexOf(u8, first, " version ") orelse return error.FirstLine;
    // The generator's name stands between ` by ` and ` version `.
    if (v <= first_head.len) return error.FirstLine;
    const version = first[v + " version ".len ..];
    if (version.len == 0 or std.mem.indexOfScalar(u8, version, ' ') != null) return error.FirstLine;
    const generator = first[first_head.len..v];
    const name = generator[0 .. std.mem.indexOf(u8, generator, " (") orelse generator.len];
    if (name.len == 0) return error.FirstLine;

    const last_head = try std.fmt.allocPrint(a, "# {s} ", .{rust.do_not_edit});
    defer a.free(last_head);
    if (!std.mem.startsWith(u8, last, last_head)) return error.LastLine;
    const rest = last[last_head.len..];
    if (!std.mem.startsWith(u8, rest, name)) return error.OtherGenerator;
    const after = rest[name.len..];
    if (after.len == 0 or std.mem.indexOfScalar(u8, ".; ", after[0]) == null) return error.OtherGenerator;
}

const Text = struct { name: []const u8, text: []const u8 };

const zig_texts = [_]Text{
    .{ .name = "aws_act.zig init_text", .text = aws_act.init_text },
    .{ .name = "aws_act.zig parts_init_text", .text = aws_act.parts_init_text },
    .{ .name = "proto_gen.zig init_text", .text = proto_gen.init_text },
    .{ .name = "proto_gen.zig parts_init_text", .text = proto_gen.parts_init_text },
};

test "every __init__.mojo header the Zig rule actions write is in the form header.rs writes" {
    const rust = try rustHeader(header_rs);
    for (zig_texts) |z| {
        agree(t.allocator, rust, z.text) catch |e| {
            std.debug.print(
                "{s} disagrees with src/header.rs ({s}): GENERATED_TOKEN is \"{s}\", DO_NOT_EDIT is \"{s}\", the text is:\n{s}",
                .{ z.name, @errorName(e), rust.token, rust.do_not_edit, z.text },
            );
            return e;
        };
    }
}

// The cases below run the reading and the agreement on texts of their own: the
// form agreed with, and each form refused.

const rust_fake = Rust{ .token = "@generated", .do_not_edit = "DO NOT EDIT. Generated by" };

test "agree: the two-line form with the constants" {
    try agree(t.allocator, rust_fake, "# @generated by g (x.bzl) version 2\n# DO NOT EDIT. Generated by g; beside it.\n");
    // render's own forms, with no pin and with the tail of pinned inputs.
    try agree(t.allocator, rust_fake, "# @generated by g version 1\n# DO NOT EDIT. Generated by g.\n");
    try agree(t.allocator, rust_fake, "# @generated by the g rules version 1\n# DO NOT EDIT. Generated by the g rules from the inputs pinned above.\n");
}

test "agree: a last line naming another generator than the first fails" {
    try t.expectError(error.OtherGenerator, agree(t.allocator, rust_fake, "# @generated by a version 2\n# DO NOT EDIT. Generated by b; beside it.\n"));
    // The first line's name is a prefix of the last line's word, not the word.
    try t.expectError(error.OtherGenerator, agree(t.allocator, rust_fake, "# @generated by g version 2\n# DO NOT EDIT. Generated by gx.\n"));
    try t.expectError(error.OtherGenerator, agree(t.allocator, rust_fake, "# @generated by g version 2\n# DO NOT EDIT. Generated by g\n"));
    // DO_NOT_EDIT shortened on the Rust side: the Zig text still starts with it,
    // but no longer names the generator right after it.
    const shorter = Rust{ .token = "@generated", .do_not_edit = "DO NOT EDIT. Generated" };
    try t.expectError(error.OtherGenerator, agree(t.allocator, shorter, "# @generated by g version 2\n# DO NOT EDIT. Generated by g.\n"));
    // DO_NOT_EDIT with no generator's name after it.
    try t.expectError(error.OtherGenerator, agree(t.allocator, rust_fake, "# @generated by g version 2\n# DO NOT EDIT. Generated by \n"));
}

test "agree: a last line spelled otherwise than DO_NOT_EDIT fails" {
    try t.expectError(error.LastLine, agree(t.allocator, rust_fake, "# @generated by g version 2\n# DO NOT EDIT. Regenerate with x. Generated by g.\n"));
    try t.expectError(error.LastLine, agree(t.allocator, rust_fake, "# @generated by g version 2\n# Do not edit. Generated by g.\n"));
    // DO_NOT_EDIT changed on the Rust side: the Zig text no longer agrees.
    const changed = Rust{ .token = "@generated", .do_not_edit = "DO NOT EDIT. Written by" };
    try t.expectError(error.LastLine, agree(t.allocator, changed, "# @generated by g version 2\n# DO NOT EDIT. Generated by g.\n"));
}

test "agree: a first line without the token, the generator or the version fails" {
    try t.expectError(error.FirstLine, agree(t.allocator, rust_fake, "# generated by g version 2\n# DO NOT EDIT. Generated by g.\n"));
    try t.expectError(error.FirstLine, agree(t.allocator, rust_fake, "# @generated by g\n# DO NOT EDIT. Generated by g.\n"));
    try t.expectError(error.FirstLine, agree(t.allocator, rust_fake, "# @generated by version 2\n# DO NOT EDIT. Generated by g.\n"));
    try t.expectError(error.FirstLine, agree(t.allocator, rust_fake, "# @generated by g version \n# DO NOT EDIT. Generated by g.\n"));
    try t.expectError(error.FirstLine, agree(t.allocator, rust_fake, "# @generated by g version 2 3\n# DO NOT EDIT. Generated by g.\n"));
    try t.expectError(error.FirstLine, agree(t.allocator, rust_fake, "# @generated by  (x.bzl) version 2\n# DO NOT EDIT. Generated by g.\n"));
    const changed = Rust{ .token = "@autogenerated", .do_not_edit = rust_fake.do_not_edit };
    try t.expectError(error.FirstLine, agree(t.allocator, changed, "# @generated by g version 2\n# DO NOT EDIT. Generated by g.\n"));
}

test "agree: a text that is not two newline-ended lines fails" {
    try t.expectError(error.NoFinalNewline, agree(t.allocator, rust_fake, "# @generated by g version 2\n# DO NOT EDIT. Generated by g."));
    try t.expectError(error.NoFinalNewline, agree(t.allocator, rust_fake, ""));
    try t.expectError(error.NotTwoLines, agree(t.allocator, rust_fake, "# @generated by g version 2\n"));
    try t.expectError(error.NotTwoLines, agree(t.allocator, rust_fake, "# @generated by g version 2\n# input a sha256:aa\n# DO NOT EDIT. Generated by g.\n"));
}

test "rustConst: the text of the one plain literal" {
    try t.expectEqualStrings("a b.", try rustConst("X", "//! doc\npub const X: &str = \"a b.\";\npub const Y: &str = \"c\";\n"));
}

test "rustConst: a missing, doubled, escaped or unclosed constant is refused" {
    try t.expectError(error.NoConstant, rustConst("X", "//! doc\npub const Y: &str = \"a\";\n"));
    // Not public, or not a &str: not the constant.
    try t.expectError(error.NoConstant, rustConst("X", "//! doc\nconst X: &str = \"a\";\npub const X: String = 1;\n"));
    try t.expectError(error.TwoConstants, rustConst("X", "//! doc\npub const X: &str = \"a\";\npub const X: &str = \"b\";\n"));
    try t.expectError(error.NotPlainLiteral, rustConst("X", "//! doc\npub const X: &str = \"a\\\"b\";\n"));
    try t.expectError(error.NotPlainLiteral, rustConst("X", "//! doc\npub const X: &str = \"a\\nb\";\n"));
    try t.expectError(error.NotPlainLiteral, rustConst("X", "//! doc\npub const X: &str = \"a\nb\";\n"));
    try t.expectError(error.NotPlainLiteral, rustConst("X", "//! doc\npub const X: &str = \"a"));
}

test "rustHeader: header.rs's render writes each line in the form read here, once" {
    const both = "\n" ++ first_line_format ++ "\n" ++ last_line_format ++ "\npub const GENERATED_TOKEN: &str = \"@g\";\npub const DO_NOT_EDIT: &str = \"D\";\n";
    const r = try rustHeader(both);
    try t.expectEqualStrings("@g", r.token);
    try t.expectEqualStrings("D", r.do_not_edit);
    try t.expectError(error.RenderFormChanged, rustHeader("\n" ++ first_line_format ++ "\npub const GENERATED_TOKEN: &str = \"@g\";\npub const DO_NOT_EDIT: &str = \"D\";\n"));
    try t.expectError(error.RenderFormChanged, rustHeader("\n" ++ last_line_format ++ "\npub const GENERATED_TOKEN: &str = \"@g\";\npub const DO_NOT_EDIT: &str = \"D\";\n"));
    try t.expectError(error.RenderFormChanged, rustHeader(both ++ first_line_format));
    try t.expectError(error.NoConstant, rustHeader("\n" ++ first_line_format ++ "\n" ++ last_line_format ++ "\npub const GENERATED_TOKEN: &str = \"@g\";\n"));
}
