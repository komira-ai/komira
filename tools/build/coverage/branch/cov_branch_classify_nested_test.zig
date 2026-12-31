//! cov_branch_classify's cases on fixtures/r.ll and r.mojo (README.md#tests,
//! "String lifetime"), numbered 17 to 17c: the destructor of a String that is
//! a field of a struct, which Mojo 1.3.0 addresses from the struct holding
//! it. r.ll is three functions of the IR Mojo 1.3.0 made of r.mojo (the
//! harness says what was renamed). Each runs the shipped executable
//! (cov_branch_classify_harness.zig) and says the defect it catches.

const std = @import("std");
const h = @import("cov_branch_classify_harness.zig");

/// r.ll names the standard library in the layout Mojo has since 1.1.
const FLAGS = h.IO ++ h.MAP ++ [_][]const u8{ "--stdlib", "Mojo/stdlib/", "--exclude", "Mojo/stdlib/", "--exclude-file", "<unknown>" };

const SUMMARY = "1 measured file(s): 4 source decision(s) (if 1, elif 2, while 0, and 0, or 0, for-in 0, try 1; 0 right operand(s) derived, 0 and/or result(s) no test reads, 0 a second test of one decision), 28 compiler-made (String lifetime 28, + 0, call( 0, [ 0, // 0, % 0) not written; 0 branch(es) outside the measured sources";

/// In `field_write`: the address of the flags word of `e.name`, `e` an Entry
/// (a String, a struct of one Int, an Int), at `e.end` (80:19).
const flags80 = "  %11 = getelementptr " ++ entry ++ ", ptr %7, i32 0, i32 0, i32 2, !dbg !46781";
const entry = "{ { ptr, i64, i64 }, { i64 }, i64 }";
const refusal80 = "src/pkg/r.mojo:80:19: a br at '.en' is neither a source decision nor a known compiler-made branch";

fn classify(c: *h.Case, ir: []const u8) !h.Run {
    try c.write("v.ll", ir);
    return c.exec(&FLAGS);
}

/// r.ll with each line equal to `old` replaced by `new`.
fn variant(c: *h.Case, old: []const u8, new: []const u8) ![]const u8 {
    var e = try h.Ir.of(c.a(), h.r_ll);
    try e.subExact(old, new);
    return e.text();
}

/// r.ll with the flags word of 80:19 at `operands` of its getelementptr.
fn address(c: *h.Case, operands: []const u8) ![]const u8 {
    return variant(c, flags80, try std.fmt.allocPrint(c.a(), "  %11 = getelementptr {s}, !dbg !46781", .{operands}));
}

// 17. The IR Mojo 1.3.0 made of `field_write`, `kind_of` and `try_name`: the
// golden output, byte for byte. A struct holding a String dies at the token
// that last used it: a field's name (`slot.level = e.end`, 80:19), the `==`
// of the last `elif` (71:17), the `(` of a raising call in a `try:` body
// (93:22), and, in the first two arms of the chain, the `if` (67:5). Its
// four branches there are the String's destructor. The decisions of the same
// lines stay: the `if` (67,5) and the `elif` (71,5), both arms, and the
// `try` (93,22), returned once and raised once. Catches: such a destructor
// refused (as an unknown branch, or as a br in a try body that is no error
// flag), recorded as more decisions of the `if`, whose arms no test can
// take, or dropped together with the line's decision.
test "17 nested golden: r.ll gives r.golden.info byte for byte" {
    var c = try h.Case.init("nested golden");
    defer c.deinit();
    const r = try classify(&c, h.r_ll);
    try r.exits(0);
    try r.golden(h.r_golden, "the output differs from fixtures/r.golden.info");
    try r.says(SUMMARY);
    try r.lacks("BRDA:80,", "the destructor at 80,19 was recorded as a decision");
    try r.counts("BRDA:67,", 2, "67 does not hold the if's two arms alone (a destructor's branch recorded as the if's)");
    try r.counts("BRDA:71,", 2, "71 does not hold the elif's two arms alone");
    try r.counts("BRDA:93,", 2, "93 does not hold the try's two arms alone");
}

// 17a. A decision that tests such a flags word computed at another token
// stays a decision: the `elif` at 71:5 on the test computed at 71:17.
// Catches: a decision dropped for the shape of its condition alone.
test "17a a decision on a nested String's flags test: recorded" {
    var c = try h.Case.init("decision on the shape");
    defer c.deinit();
    var e = try h.Ir.of(c.a(), h.r_ll);
    try e.subStart("  br i1 %105, ", "  br i1 %109, ");
    const r = try classify(&c, try e.text());
    try r.exits(0);
    try r.golden(h.r_golden, "the elif at 71,5 is not the decision it was");
}

// 17b. The String at any depth and position, and `inbounds`: the same
// output. Catches: only the first field, or only one level, followed.
test "17b the String at other places of the struct: the same output" {
    var c = try h.Case.init("");
    defer c.deinit();
    for ([_][]const u8{
        "inbounds " ++ entry ++ ", ptr %7, i32 0, i32 0, i32 2",
        "{ { ptr, i64, i64 } }, ptr %7, i32 0, i32 0, i32 2",
        "{ i64, { ptr, i64, i64 }, {} }, ptr %7, i32 0, i32 1, i32 2",
        "{ [4 x { i64, i64 }], <2 x i64>, { ptr, i64, i64 } }, ptr %7, i32 0, i32 2, i32 2",
        "{ i64, { { ptr, i64, i64 }, { ptr, i64, i64 } } }, ptr %7, i32 0, i32 1, i32 1, i32 2",
    }) |operands| {
        c.name = operands;
        const r = try classify(&c, try address(&c, operands));
        try r.exits(0);
        try r.golden(h.r_golden, "a String at this place changed the output");
    }
}

// 17c. Any other word, masked and tested as the flags word is, is refused as
// before. Catches: the rule widened past the String (any field 2, any
// nested struct, an element chosen at run time, a path the type does not
// have).
test "17c any other address: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    for ([_][]const u8{
        entry ++ ", ptr %7, i32 0, i32 2", // field 2 of the outer struct: e.end
        entry ++ ", ptr %7, i32 0, i32 0, i32 1", // the String's length
        entry ++ ", ptr %7, i32 0, i32 1, i32 2", // no such field of { i64 }
        entry ++ ", ptr %7, i32 0, i32 3, i32 2", // no such field of the struct
        entry ++ ", ptr %7, i32 0, i32 0, i32 2, i32 0", // a step past the word
        entry ++ ", ptr %7, i32 1, i32 0, i32 2", // the next struct in memory
        entry ++ ", ptr %7, i32 0, i32 0, i32 %8", // a field chosen at run time
        entry ++ ", ptr %7, i32 0, i64 0, i32 2", // an index of another type
        entry ++ ", ptr %7, i32 0", // no field
        entry ++ ", ptr %7", // no index
        entry, // no pointer
        "{ { ptr, i64, ptr }, i64 }, ptr %7, i32 0, i32 0, i32 2", // another struct
        "{ { ptr, i64, i64, i64 }, i64 }, ptr %7, i32 0, i32 0, i32 2", // a longer struct
        "[2 x { ptr, i64, i64 }], ptr %7, i32 0, i32 0, i32 2", // an array
        "{ { ptr, i64, i64 }, ptr %7, i32 0, i32 0, i32 2", // a type that never closes
        "}, ptr %7, i32 0, i32 0, i32 2", // no type
    }) |operands| {
        c.name = operands;
        const r = try classify(&c, try address(&c, operands));
        try r.exits(1);
        try r.says(refusal80);
        try r.nothing_written();
    }
}
