//! The test kit of the side-by-side tools (rerun_check, no_gate_check, side_by_side): only their
//! tests import it.
//!
//! `Owning`: an allocator for the tests that sweep allocation failures (std.testing.checkAllAllocationFailures):
//! every allocation goes to the allocator under it, so each place that allocates can be the one
//! that fails, and `deinit` frees what the code under test kept, as an arena would. The tools
//! allocate from an arena and never free; under the sweep's counting allocator that would read as
//! a leak.
const std = @import("std");

const Block = struct { ptr: [*]u8, len: usize, alignment: std.mem.Alignment };

pub const Owning = struct {
    child: std.mem.Allocator,
    blocks: std.ArrayList(Block) = .empty,

    pub fn init(child: std.mem.Allocator) Owning {
        return .{ .child = child };
    }

    pub fn deinit(self: *Owning) void {
        for (self.blocks.items) |b| self.child.rawFree(b.ptr[0..b.len], b.alignment, @returnAddress());
        self.blocks.deinit(std.testing.allocator);
    }

    pub fn allocator(self: *Owning) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn find(self: *Owning, ptr: [*]u8) usize {
        for (self.blocks.items, 0..) |b, i| if (b.ptr == ptr) return i;
        unreachable;
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *Owning = @ptrCast(@alignCast(ctx));
        const p = self.child.rawAlloc(len, alignment, ra) orelse return null;
        self.blocks.append(std.testing.allocator, .{ .ptr = p, .len = len, .alignment = alignment }) catch @panic("out of memory");
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *Owning = @ptrCast(@alignCast(ctx));
        if (!self.child.rawResize(memory, alignment, new_len, ra)) return false;
        self.blocks.items[self.find(memory.ptr)].len = new_len;
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *Owning = @ptrCast(@alignCast(ctx));
        const p = self.child.rawRemap(memory, alignment, new_len, ra) orelse return null;
        const i = self.find(memory.ptr);
        self.blocks.items[i].ptr = p;
        self.blocks.items[i].len = new_len;
        return p;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *Owning = @ptrCast(@alignCast(ctx));
        self.child.rawFree(memory, alignment, ra);
        _ = self.blocks.swapRemove(self.find(memory.ptr));
    }
};
