//! red_builds_password_iterations: the iteration count PasswordHash.create
//! and dummy write is held at compile time to the range verify reads back
//! (`_storable_iterations`, src/password/src/password/password_hash.mojo). Each row's
//! program asks for a count one past an end of that range
//! (tests//negative/password_iterations) and must fail to compile on the farm
//! with the assertion's message (lib/reds.zig):
//!
//!   - 599,999, one below MIN_STORED_ITERATIONS;
//!   - 10,000,001, one above MAX_STORED_ITERATIONS.
//!
//! Catches an assertion dropped or turned around, which would let a lowered
//! or raised PBKDF2_ITERATIONS build and write hashes that verify refuses.
//! Both ends of the range build: src/password's welded test
//! test_password_hash.
const std = @import("std");
const lib = @import("lib/lib.zig");

const N = "tests//negative/password_iterations:";

const ROWS = [_]lib.Row{
    .{
        .name = "count_below_stored_range_does_not_build",
        .target = N ++ "below_min",
        .text = "constraint failed: the iteration count written is below MIN_STORED_ITERATIONS, so verify would refuse every hash written at it",
        .also = &.{"below_min.mojo:7:5: error: function instantiation failed"},
    },
    .{
        .name = "count_above_stored_range_does_not_build",
        .target = N ++ "above_max",
        .text = "constraint failed: the iteration count written is above MAX_STORED_ITERATIONS, so verify would refuse every hash written at it",
        .also = &.{"above_max.mojo:7:5: error: function instantiation failed"},
    },
};

fn body(c: *lib.Ctx) !void {
    try c.reds(&ROWS);
}

pub fn main() u8 {
    return lib.main(body);
}
