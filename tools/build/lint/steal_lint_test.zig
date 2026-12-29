//! The scenarios of the steal lint (steal_lint.zig), run by
//! `zig test steal_lint_test.zig` (BUCK: :steal_lint_test, which the tool is
//! built behind). Each test is one scenario over a small tree: a
//! `StealableTask` with a field of a denied type (one per type of the deny
//! list), a denied type reached through a name of its file, a struct the lint
//! does not read, a field that is allowed, or the result, with the exact lines
//! the check prints.

const std = @import("std");
const sl = @import("steal_lint.zig");
const testing = std.testing;

fn expectFindings(files: []const sl.File, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const got = try sl.check(arena.allocator(), .{ .files = files, .site_prefix = "komira//" });
    if (got.findings.len != want.len) {
        std.debug.print("want {d} findings, got {d}:\n", .{ want.len, got.findings.len });
        for (got.findings) |g| std.debug.print("  {s}\n", .{g});
        return error.TestUnexpectedResult;
    }
    for (want, got.findings) |w, g| try testing.expectEqualStrings(w, g);
}

const why = " -- a StealableTask's next step may run on another thread (docs/design/work_stealing_runtime.md, \"Thread safety in Mojo\")";

fn site(comptime path: []const u8, comptime line: []const u8, comptime what: []const u8) []const u8 {
    return "komira//" ++ path ++ ":" ++ line ++ ": " ++ what ++ why;
}

/// A task with one field of type `ty`, the field on line 4.
fn task(comptime ty: []const u8) []const u8 {
    return "from async_rt.work_stealing.task_cell import StealableTask\n" ++
        "\n" ++
        "struct _Task(StealableTask):\n" ++
        "    var held: " ++ ty ++ "\n" ++
        "    var n: Int\n";
}

fn expectDenied(comptime ty: []const u8, comptime denied: []const u8, comptime reason: []const u8) !void {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents = task(ty) }}, &.{
        site("src/store_a/task.mojo", "4", "_Task.held: " ++ ty ++ ": holds " ++ denied ++ ", " ++ reason),
    });
}

// ---- the deny list: one negative case per denied type ----

test "a StealableTask holding an UnsafePointer fails the lint" {
    try expectDenied("UnsafePointer[UInt8, MutExternalOrigin]", "UnsafePointer", "a raw pointer");
}

test "a StealableTask holding a Pointer borrow fails the lint" {
    try expectDenied("Pointer[List[Int], origin]", "Pointer", "a borrow");
}

test "a StealableTask holding a TaskContext fails the lint" {
    try expectDenied("TaskContext", "TaskContext", "its worker's and its reactor's address");
}

test "a StealableTask holding a worker address fails the lint" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents = "struct _Task(StealableTask):\n    var worker_addr: Int\n" }}, &.{
        site("src/store_a/task.mojo", "2", "_Task.worker_addr: Int: names a worker's or a reactor's address"),
    });
}

test "a StealableTask holding a reactor address fails the lint" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents = "struct _Task(StealableTask):\n    var reactor_addr: Int\n" }}, &.{
        site("src/store_a/task.mojo", "2", "_Task.reactor_addr: Int: names a worker's or a reactor's address"),
    });
}

test "a StealableTask holding a Reactor fails the lint" {
    try expectDenied("Reactor[NoopSink]", "Reactor", "a per-core reactor");
}

test "a StealableTask holding an IoSubsystem fails the lint" {
    try expectDenied("IoSubsystem[NoopSink]", "IoSubsystem", "a per-core reactor");
}

test "a StealableTask holding a MorselStepCtx fails the lint" {
    try expectDenied("MorselStepCtx[NoopSink, origin]", "MorselStepCtx", "a borrow of its worker's reactor");
}

test "a StealableTask holding a StateBoundWork fails the lint" {
    try expectDenied("StateBoundWork[_Ctx, origin]", "StateBoundWork", "a borrowed erased handle");
}

test "a StealableTask holding a NestedBorrowBundle fails the lint" {
    try expectDenied("NestedBorrowBundle[_State, _Morsel]", "NestedBorrowBundle", "a borrowed erased handle");
}

test "a StealableTask that builds a borrowed erased handle fails the lint" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\struct _Task(StealableTask):
    \\    var handle: ErasedHandleBase
    \\
    \\    def __init__(out self, pool: Int):
    \\        self.handle = make_borrowed_erased[_Work](pool)
    }}, &.{
        site("src/store_a/task.mojo", "5", "_Task: make_borrowed_erased: builds a borrowed erased handle"),
    });
}

test "a StealableTask holding a PerCorePool fails the lint" {
    try expectDenied("OwnedPointer[PerCorePool[TcpStream]]", "PerCorePool", "per-thread state");
}

test "a StealableTask holding an H2ClientPool fails the lint" {
    try expectDenied("Optional[OwnedPointer[H2ClientPool[TcpStream]]]", "H2ClientPool", "per-thread state");
}

test "a StealableTask holding the TLS SessionCache fails the lint" {
    try expectDenied("SessionCache", "SessionCache", "per-thread state");
}

test "a StealableTask holding an HttpServer fails the lint" {
    try expectDenied("HttpServer[_Handler]", "HttpServer", "per-thread state");
}

// ---- a denied type reached through a name of the same file ----

test "a denied type behind a module-level alias fails the lint, naming the alias" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\comptime _Raw = UnsafePointer[UInt8, MutExternalOrigin]
    \\comptime _Bytes: AnyType = _Raw
    \\
    \\struct _Task(StealableTask):
    \\    var p: Optional[_Bytes]
    }}, &.{
        site("src/store_a/task.mojo", "5", "_Task.p: Optional[_Bytes]: holds UnsafePointer (through _Bytes, _Raw), a raw pointer"),
    });
}

test "a denied type behind an alias of the struct fails the lint" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\struct _Task(StealableTask):
    \\    comptime Output = Int
    \\    comptime R = Reactor[NoopSink]
    \\
    \\    var r: Self.R
    }}, &.{
        site("src/store_a/task.mojo", "5", "_Task.r: Self.R: holds Reactor (through R), a per-core reactor"),
    });
}

test "a denied type in a field of a struct of the same file fails the lint, naming the struct" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\struct _Holder(Movable):
    \\    var ok: Int
    \\    var r: Reactor[NoopSink]
    \\
    \\@fieldwise_init
    \\struct _Task(StealableTask):
    \\    var h: OwnedPointer[_Holder]
    }}, &.{
        site("src/store_a/task.mojo", "7", "_Task.h: OwnedPointer[_Holder]: holds Reactor (through _Holder), a per-core reactor"),
    });
}

test "names that refer to each other end the search and find nothing" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\struct _A(Movable):
    \\    var b: OwnedPointer[_B]
    \\
    \\struct _B(Movable):
    \\    var a: Optional[OwnedPointer[_A]]
    \\
    \\struct _Task(StealableTask):
    \\    var a: _A
    }}, &.{});
}

test "an alias of one struct is read only in that struct and in the structs the search enters" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\struct _Other(Movable):
    \\    comptime R = Reactor[NoopSink]
    \\    var n: Int
    \\
    \\struct _Holder(Movable):
    \\    comptime P = UnsafePointer[UInt8, MutExternalOrigin]
    \\    var p: Self.P
    \\
    \\struct _Task(StealableTask):
    \\    var x: R
    \\    var h: _Holder
    }}, &.{
        site("src/store_a/task.mojo", "11", "_Task.h: _Holder: holds UnsafePointer (through _Holder, P), a raw pointer"),
    });
}

test "a module alias over several lines or with parameters is followed; comptime if and assert are not aliases" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\comptime if HAS_IO == True:
    \\    comptime Q = Int
    \\comptime assert WIDTH == 8, "a byte"
    \\comptime _Wide = Optional[
    \\    UnsafePointer[UInt8, MutExternalOrigin]
    \\]
    \\comptime _Ptr[T: AnyType] = UnsafePointer[T, MutExternalOrigin]
    \\
    \\struct _Task(StealableTask):
    \\    var w: _Wide
    \\    var p: _Ptr[Int]
    \\    var n: Q
    }}, &.{
        site("src/store_a/task.mojo", "10", "_Task.w: _Wide: holds UnsafePointer (through _Wide), a raw pointer"),
        site("src/store_a/task.mojo", "11", "_Task.p: _Ptr[Int]: holds UnsafePointer (through _Ptr), a raw pointer"),
    });
}

// ---- which structs are read ----

test "a struct that refines StealableTask through a trait is read" {
    try expectFindings(&.{
        .{ .path = "src/store_a/traits.mojo", .contents = "trait ServerTask(StealableTask):\n    pass\n\ntrait EdgeTask(Movable, ServerTask):\n    pass\n" },
        .{ .path = "src/store_b/task.mojo", .contents = "struct _Edge(EdgeTask):\n    var r: Reactor[NoopSink]\n" },
    }, &.{
        site("src/store_b/task.mojo", "2", "_Edge.r: Reactor[NoopSink]: holds Reactor, a per-core reactor"),
    });
}

test "a header over several lines, a qualified trait and every field are read" {
    try expectFindings(&.{.{ .path = "src/async_rt/tests/test_x.mojo", .contents =
    \\struct _Task[
    \\    H: SuspendableHandler, origin: Origin
    \\](
    \\    Movable, task_cell.StealableTask
    \\):
    \\    """A task.
    \\
    \\    var not_a_field: UnsafePointer[UInt8]
    \\    """
    \\
    \\    var a: Int  # a Reactor in a comment
    \\    var p: UnsafePointer[
    \\        UInt8, MutExternalOrigin
    \\    ]
    \\    var b: Pointer[Int, origin]
    }}, &.{
        site("src/async_rt/tests/test_x.mojo", "12", "_Task.p: UnsafePointer[ UInt8, MutExternalOrigin ]: holds UnsafePointer, a raw pointer"),
        site("src/async_rt/tests/test_x.mojo", "15", "_Task.b: Pointer[Int, origin]: holds Pointer, a borrow"),
    });
}

test "a parameter bound, a struct that does not declare the trait, and locals of a method are not read" {
    try expectFindings(&.{.{ .path = "src/async_rt/work_stealing/ring.mojo", .contents =
    \\struct _Ring[T: StealableTask](Movable, Deinitable):
    \\    var slots: UnsafePointer[UInt8, MutExternalOrigin]
    \\
    \\struct Plain(Movable):
    \\    var r: Reactor[NoopSink]
    \\
    \\struct _Task(StealableTask):
    \\    var n: Int
    \\
    \\    def step(mut self, mut io: StepIo) -> TaskStep[Int]:
    \\        var p = UnsafePointer(to=self.n)
    \\        var reactor_addr = Int(p)
    \\        return TaskStep[Int].done(reactor_addr)
    \\
    \\struct After(Movable):
    \\    var r: Reactor[NoopSink]
    }}, &.{});
}

test "the allowed fields of a task are not findings" {
    try expectFindings(&.{.{ .path = "src/async_rt/work_stealing/handler_task.mojo", .contents =
    \\struct HandlerTask[H: SuspendableHandler](StealableTask):
    \\    comptime Output = Self.H.Resp
    \\
    \\    var _handler: Self.H
    \\    var _reactor: TaskReactor
    \\    var shared: SharedReactor
    \\    var reg: Optional[Registration]
    \\    var timer: Optional[Timer]
    \\    var pool: BlockingPool[_Job]
    \\    var call: Optional[BlockingCall[_Job]]
    \\    var board: ArcPointer[_Board]
    \\    var owned: OwnedPointer[List[UInt8]]
    \\    var token: CancellationToken
    \\    var config: HttpServerConfig
    \\    var my: MyReactor
    \\    var reactor: ReactorHandleImpl
    \\    var worker_address_note: String
    \\    var s: String
    }}, &.{});
}

test "two names in one field and two tasks in one file are each reported at their line" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\struct _One(StealableTask):
    \\    var a: SessionCache
    \\
    \\struct _Two(StealableTask):
    \\    var b, c: HttpServer[_H]
    }}, &.{
        site("src/store_a/task.mojo", "2", "_One.a: SessionCache: holds SessionCache, per-thread state"),
        site("src/store_a/task.mojo", "5", "_Two.b, c: HttpServer[_H]: holds HttpServer, per-thread state"),
    });
}

test "a file with CRLF line ends is read like one with LF" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents = "struct _Task(StealableTask):\r\n    var n: Int\r\n\r\n    var r: Reactor[NoopSink]\r\n" }}, &.{
        site("src/store_a/task.mojo", "4", "_Task.r: Reactor[NoopSink]: holds Reactor, a per-core reactor"),
    });
}

test "a trait named inside brackets of the conformance list does not make a struct read" {
    try expectFindings(&.{.{ .path = "src/store_a/task.mojo", .contents =
    \\trait Wrapped(Holds[StealableTask]):
    \\    pass
    \\
    \\struct Adapter(Wraps[StealableTask], Wrapped):
    \\    var p: UnsafePointer[UInt8, MutExternalOrigin]
    \\
    \\struct _Task(StealableTask):
    \\    var n: Int
    }}, &.{});
}

// ---- the result ----

test "a tree with no struct declaring StealableTask is a finding" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const got = try sl.check(arena.allocator(), .{
        .files = &.{.{ .path = "src/async_rt/m.mojo", .contents = "trait StealableTask(Movable):\n    pass\n\nstruct _Ring[T: StealableTask](Movable):\n    var n: Int\n" }},
        .site_prefix = "komira//",
    });
    try testing.expectEqual(@as(usize, 0), got.checked);
    try testing.expectEqual(@as(usize, 1), got.findings.len);
    try testing.expectEqualStrings("steal_lint: no struct of the tree declares StealableTask or a trait that refines it, so nothing was checked", got.findings[0]);
}

test "the result: success names the count, failure escapes and lists the findings, drops control bytes, and stops at 200 lines" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok = try sl.check(a, .{ .files = &.{.{ .path = "src/a/t.mojo", .contents = task("Int") }}, .site_prefix = "" });
    try testing.expectEqual(@as(usize, 1), ok.checked);
    try testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"success\", \"message\": \"steal_lint: 1 StealableTask struct(s) checked\"}}\n",
        try sl.resultJson(a, &.{}, ok.checked),
    );
    const lines = try sl.report(a, &.{"/stage/src/a/t.mojo:4: _Task.held: Reactor[\"q\"]\t\\"}, "/stage/", "komira//");
    try testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"steal_lint: 1 finding line(s)\\nkomira//src/a/t.mojo:4: _Task.held: Reactor[\\\"q\\\"]\\t\\\\\\n\"}}\n",
        try sl.resultJson(a, lines, 1),
    );
    try testing.expectEqualStrings(
        "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"steal_lint: 1 finding line(s)\\na\\n\"}}\n",
        try sl.resultJson(a, &.{"a\x01\x1f\r"}, 1),
    );
    var many: [201][]const u8 = undefined;
    for (&many, 0..) |*m, k| m.* = try std.fmt.allocPrint(a, "f{d}", .{k});
    const capped = try sl.resultJson(a, &many, 201);
    try testing.expect(std.mem.startsWith(u8, capped, "{\"version\": 1, \"data\": {\"status\": \"failure\", \"message\": \"steal_lint: 201 finding line(s)\\n"));
    try testing.expect(std.mem.indexOf(u8, capped, "\\nf199\\n") != null);
    try testing.expect(std.mem.indexOf(u8, capped, "f200") == null);
}
