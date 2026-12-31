# komira_arrow_binding: an Arrow IPC file's scan binding through the two-call
# protocol.
#
# Rows: a good file (the Arrow IPC File format, written by pyarrow: two columns,
# an int64 `n` and a utf8 `s`, one row) gives the binding bytes (naming the path
# and the Arrow IPC kind) by the protocol: zero capacity and one byte
# short give -4 with the length and write nothing, an exact and a larger buffer
# give the same bytes and write nothing past them; a NULL context is -1 and
# writes nothing; a NULL path or NULL out_len is -2 with a last error; a missing
# file, a text file and an Arrow IPC stream (no `ARROW1` at the head) are -3 with
# a last error naming the path, the last two at step bind; a good call after a
# refusal leaves no error.
#
# A gate driver of //src/so:libkomira. It has no dependency: it opens
# the library with dlopen (RTLD_NOW, through OwnedDLHandle) and calls the
# C symbols as a foreign host would. A context handle, a string and a buffer
# are passed as the integer word of their address (a `void *` and an Int are
# passed the same way on both supported targets); NULL is the word 0. The
# inputs are files the driver writes under $TEST_TMPDIR.

from std.ffi import OwnedDLHandle
from std.memory.alloc import unsafe_alloc
from std.os import getenv
from std.sys import CompilationTarget

comptime LIB = "./libkomira.dylib" if CompilationTarget.is_macos() else "./libkomira.so"
comptime SENTINEL = UInt8(0xAB)
comptime CAP = 8192

# interop_single_row.arrow of src/arrow_ipc/tests/fixtures/arrow_ipc, byte for
# byte as pyarrow wrote it.
comptime _FILE_HEX = (
    "4152524f57310000ffffffffa80000001000000000000a000c000600050008000a000000000104000c00000008000800"
    "000004000800000004000000020000004000000004000000d8ffffff0000010510000000180000000400000000000000"
    "01000000730000000400040004000000100014000800060007000c00000010001000000000000102100000001c000000"
    "0400000000000000010000006e00000008000c000800070008000000000000014000000000000000ffffffffc8000000"
    "14000000000000000c0016000600050008000c000c0000000003040018000000200000000000000000000a0018000c00"
    "040008000a0000006c000000100000000100000000000000000000000500000000000000000000000100000000000000"
    "080000000000000008000000000000001000000000000000000000000000000010000000000000000800000000000000"
    "180000000000000004000000000000000000000002000000010000000000000001000000000000000100000000000000"
    "00000000000000000000000000000000000000000000000000000000040000006f6e6c7900000000ffffffff00000000"
    "100000000c001400060008000c0010000c0000000000040038000000280000000400000001000000b800000000000000"
    "d00000000000000020000000000000000000000000000000080008000000040008000000040000000200000040000000"
    "04000000d8ffffff00000105100000001800000004000000000000000100000073000000040004000400000010001400"
    "0800060007000c00000010001000000000000102100000001c0000000400000000000000010000006e00000008000c00"
    "08000700080000000000000140000000d00000004152524f5731"
)


def _expect(ok: Bool, what: String) raises:
    if not ok:
        raise Error(what)


def _tmpdir() raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is unset")
    return d^


def _cstr(s: String) -> Int:
    # The address of a NUL-terminated copy of `s`. It is not freed: the driver
    # is a short-lived process and holds a handful of these.
    var b = s.as_bytes()
    var p = unsafe_alloc[UInt8](len(b) + 1)
    for i in range(len(b)):
        p[i] = b[i]
    p[len(b)] = UInt8(0)
    return Int(p)


def _write_text(name: String, text: String) raises -> String:
    var path = _tmpdir() + "/" + name
    with open(path, "w") as f:
        f.write(text)
    return path^


def _hex_value(c: UInt8) -> Int:
    if c >= UInt8(ord("0")) and c <= UInt8(ord("9")):
        return Int(c) - ord("0")
    return Int(c) - ord("a") + 10


def _from_hex(hex: String) -> List[UInt8]:
    var b = hex.as_bytes()
    var out = List[UInt8]()
    var i = 0
    while i + 1 < len(b):
        out.append(UInt8(_hex_value(b[i]) * 16 + _hex_value(b[i + 1])))
        i += 2
    return out^


def _write_bytes(name: String, bytes: List[UInt8]) raises -> String:
    var path = _tmpdir() + "/" + name
    with open(path, "w") as f:
        f.write_bytes(Span(bytes))
    return path^


def _contains(haystack: List[UInt8], needle: String) -> Bool:
    var nb = needle.as_bytes()
    var n = len(nb)
    if n == 0:
        return True
    if len(haystack) < n:
        return False
    for i in range(len(haystack) - n + 1):
        var ok = True
        for j in range(n):
            if haystack[i + j] != nb[j]:
                ok = False
                break
        if ok:
            return True
    return False


def _last_error(lib: OwnedDLHandle, ctx: Int) raises -> List[UInt8]:
    # SAFETY: allocated here and freed below; the library writes the 8 bytes of
    # `out_len` and at most CAP bytes of `buf`.
    var out_len = unsafe_alloc[UInt64](1)
    var buf = unsafe_alloc[UInt8](CAP)
    var rc = lib.call["komira_last_error", Int32](ctx, buf, UInt64(CAP), out_len)
    _expect(rc == 0, "komira_last_error returned " + String(rc))
    var text = List[UInt8]()
    for i in range(Int(out_len[0])):
        text.append(buf[i])
    buf.unsafe_free()
    out_len.unsafe_free()
    return text^


def _call(
    lib: OwnedDLHandle, ctx: Int, arg: Int, arg_len: UInt64, buf: Int, cap: UInt64, out_len: Int
) raises -> Int32:
    return lib.call["komira_arrow_binding", Int32](ctx, arg, buf, cap, out_len)


def _check_protocol(
    lib: OwnedDLHandle, ctx: Int, arg: Int, arg_len: UInt64, want: String
) raises -> List[UInt8]:
    # The two-call protocol on a good input: a probe, a buffer one byte short,
    # an exact buffer and a larger one. Returns the bytes.
    # SAFETY: allocated here and freed below; the library writes the 8 bytes of
    # `out_len` and at most `cap` bytes of `buf`, where cap is what is passed.
    var out_len = unsafe_alloc[UInt64](1)
    var buf = unsafe_alloc[UInt8](CAP)
    for i in range(CAP):
        buf[i] = SENTINEL

    out_len[0] = UInt64(0)
    var rc = _call(lib, ctx, arg, arg_len, 0, UInt64(0), Int(out_len))
    _expect(rc == -4, "zero-capacity probe returned " + String(rc) + ", want -4")
    var n = Int(out_len[0])
    _expect(n > 0 and n < CAP, "probe reported length " + String(n))

    out_len[0] = UInt64(0)
    rc = _call(lib, ctx, arg, arg_len, Int(buf), UInt64(n - 1), Int(out_len))
    _expect(rc == -4 and Int(out_len[0]) == n, "short buffer: rc " + String(rc))
    for i in range(CAP):
        _expect(buf[i] == SENTINEL, "a too-small call wrote into the buffer")

    out_len[0] = UInt64(0)
    rc = _call(lib, ctx, arg, arg_len, Int(buf), UInt64(n), Int(out_len))
    _expect(rc == 0 and Int(out_len[0]) == n, "exact buffer: rc " + String(rc))
    _expect(buf[n] == SENTINEL, "the call wrote past the reported length")
    var first = List[UInt8]()
    for i in range(n):
        first.append(buf[i])
    _expect(_contains(first, want), "the output does not hold `" + want + "`")

    for i in range(CAP):
        buf[i] = SENTINEL
    out_len[0] = UInt64(0)
    rc = _call(lib, ctx, arg, arg_len, Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == 0 and Int(out_len[0]) == n, "larger buffer: rc " + String(rc))
    _expect(buf[n] == SENTINEL, "the call wrote past the reported length")
    for i in range(n):
        _expect(buf[i] == first[i], "byte " + String(i) + " differs on the second call")

    # A call that succeeded leaves no error behind from an earlier refusal.
    _expect(len(_last_error(lib, ctx)) == 0, "a good call left an error")
    buf.unsafe_free()
    out_len.unsafe_free()
    return first^


def _check_refusals(
    lib: OwnedDLHandle,
    ctx: Int,
    arg: Int,
    arg_len: UInt64,
    bad: Int,
    bad_len: UInt64,
) raises:
    # SAFETY: allocated here and freed below.
    var out_len = unsafe_alloc[UInt64](1)
    var buf = unsafe_alloc[UInt8](CAP)

    # A NULL context is -1 and writes nothing, even beside NULL arguments.
    out_len[0] = UInt64(77)
    buf[0] = UInt8(5)
    var rc = _call(lib, 0, arg, arg_len, Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == -1, "NULL ctx returned " + String(rc) + ", want -1")
    _expect(out_len[0] == 77 and buf[0] == 5, "a NULL-context call wrote")
    rc = _call(lib, 0, 0, arg_len, 0, UInt64(0), 0)
    _expect(rc == -1, "NULL ctx and NULL args returned " + String(rc) + ", want -1")

    # A NULL input is -2 and the session says so.
    rc = _call(lib, ctx, 0, arg_len, Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == -2, "NULL input returned " + String(rc) + ", want -2")
    _expect(len(_last_error(lib, ctx)) > 0, "NULL input stored no error")
    _expect(out_len[0] == 77, "a refused call set the length")

    # A NULL out_len is -2.
    rc = _call(lib, ctx, arg, arg_len, Int(buf), UInt64(CAP), 0)
    _expect(rc == -2, "NULL out_len returned " + String(rc) + ", want -2")

    # An input the engine refuses is -3 with its message as the last error.
    rc = _call(lib, ctx, bad, bad_len, Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == -3, "a bad input returned " + String(rc) + ", want -3")
    _expect(len(_last_error(lib, ctx)) > 0, "a bad input stored no error")
    _expect(out_len[0] == 77, "a refused call set the length")
    buf.unsafe_free()
    out_len.unsafe_free()


def _stream_bytes() -> List[UInt8]:
    # The file's messages without its `ARROW1` head, footer-less in effect: a
    # stream starts with the continuation marker, not with the magic.
    var file = _from_hex(String(_FILE_HEX))
    var out = List[UInt8]()
    for i in range(8, len(file)):
        out.append(file[i])
    return out^


def _last_error_text(lib: OwnedDLHandle, ctx: Int) raises -> String:
    return String(from_utf8=Span(_last_error(lib, ctx)))


def main() raises:
    var lib = OwnedDLHandle(LIB)
    var good = _write_bytes(String("t.arrow"), _from_hex(String(_FILE_HEX)))
    var good_c = _cstr(good)
    var missing_c = _cstr(String("/no/such/file.arrow"))
    var ctx = lib.call["komira_ctx_new", Int]()
    _expect(ctx != 0, "komira_ctx_new returned NULL")
    _check_refusals(lib, ctx, good_c, UInt64(0), missing_c, UInt64(0))

    # A text file and a stream are not Arrow IPC Files: refused by name, at
    # step bind (2), with the path in the message.
    var text = _write_text(String("t.txt"), String("not an arrow file at all\n"))
    var out_len = unsafe_alloc[UInt64](1)
    var buf = unsafe_alloc[UInt8](CAP)
    var rc = _call(lib, ctx, _cstr(text), UInt64(0), Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == -3, "a text file returned " + String(rc) + ", want -3")
    _expect(
        _last_error_text(lib, ctx)
        == "arrow ipc: '" + text + "' is not an Arrow IPC file (it does not start and end with ARROW1); an Arrow IPC stream is not read",
        "a text file's last error is not the not-an-IPC-file message",
    )
    _expect(lib.call["komira_last_error_step", Int32](ctx) == 2, "the refusal is not at step bind")
    var stream = _write_bytes(String("s.arrow"), _stream_bytes())
    rc = _call(lib, ctx, _cstr(stream), UInt64(0), Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == -3, "an Arrow IPC stream returned " + String(rc) + ", want -3")
    _expect(
        _last_error_text(lib, ctx)
        == "arrow ipc: '" + stream + "' is not an Arrow IPC file (it does not start and end with ARROW1); an Arrow IPC stream is not read",
        "a stream's last error is not the not-an-IPC-file message",
    )
    buf.unsafe_free()
    out_len.unsafe_free()

    var bytes = _check_protocol(lib, ctx, good_c, UInt64(0), good)
    _expect(_contains(bytes, String("komira.arrow.ipc")), "the binding does not name the Arrow IPC kind")
    lib.call["komira_ctx_free", NoneType](ctx)
    print("ok")
