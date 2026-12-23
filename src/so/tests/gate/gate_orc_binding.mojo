# komira_orc_binding: an ORC file's scan binding through the two-call
# protocol.
#
# Rows: a good file (an ORC file written by pyarrow's ORC C++ writer, zstd
# compressed: four columns `id`, `label`, `nint` and `nflt`, 1200 rows) gives
# the binding bytes (naming the ORC kind, the path and each column) by the
# protocol: zero capacity and one byte short give -4 with the length and write
# nothing, an exact and a larger buffer give the same bytes and write nothing
# past them; a NULL context is -1 and writes nothing; a NULL path or NULL
# out_len is -2 with a last error; a missing file and a text file are -3 with
# a last error, the text file's the footer message naming its path at step
# bind; a good call after a refusal leaves no error.
#
# A gate driver of //src/so:libkomira. It has no dependency: it opens
# the library with dlopen (RTLD_NOW, through OwnedDLHandle) and calls the
# C symbols as a foreign host would. A context handle, a string and a buffer
# are passed as the integer word of their address (a `void *` and an Int are
# passed the same way on both supported targets); NULL is the word 0. The
# inputs are files the driver writes under $TEST_TMPDIR.

from std.ffi import OwnedDLHandle
from std.memory import alloc
from std.os import getenv
from std.sys import CompilationTarget

comptime LIB = "./libkomira.dylib" if CompilationTarget.is_macos() else "./libkomira.so"
comptime SENTINEL = UInt8(0xAB)
comptime CAP = 8192

# pyarrow_nullable_codec_zstd.orc of
# src/tests/e2e/komira_formats_e2e/tests/fixtures/orc, byte for byte as
# pyarrow wrote it (its generator is beside it).
comptime _FILE_HEX = (
    "4f52431300000a07120508b00950003300000a170a03000000121008b0091209080010de1218d0e85750003f00000a1d"
    "0a09000000000000000000121008a00622090a017712017a18c00c50013f00000a1d0a0700000000000000121208c007"
    "120b081410acbb01188090bf0550015d00000a2c0a0600000000000012220884081a1b09000000000000f83f11000000"
    "0000be9240190000000018d4224150011d0000c1ff0002c1ff800802c0af8010022e000028b52ffd209875000028806d"
    "b6dbea02007f5084367544110000c1ff0100c11f010032000028b52ffd6020027d000040797a787977787a7701001557"
    "152e34000028b52ffd20988d000038807bdef7bdefea020001a3088cb4140142000028b52ffd60c502bd000060cfff14"
    "140a0a140acfbf94640200bc06844aee571d1736000028b52ffd209895000048807efdfbf7efdfbfea02007b5084555a"
    "b86e090028b52ffd60201f6d25007a46901045a0dc7a8055815581558155815581558155815581558155815581558155"
    "91b462e998881221c5d2453ee080144b17d9620b1a085d648b25b6e282ee5b92470b43cd4fc9a16cf600eb00e7003c4e"
    "c32849177d36972eab37489fcda4cb6a0fe973997459b541da5c265dce559fcd65d2e51aa4cfe632e92a0dd267739964"
    "7506e9b3b97459c5499fcda4cbaa0cd2e732e9b21a83b4b94cba0c43f5d95c265dbe499fcd65d2d517a4cfe632c9aa0b"
    "d26773e9b2da82f4d94cbaacdaa4ce6661ea54368fa9b257983a556deb54b60a53a7da31752a3b85a9b36953a7b25198"
    "2a5bc7d4a94ed83a953d9b3a950953a7b2734c9d5dc2d4a96cd924e1ca46b832116e2c0be1ca40b8b20fb02bf3e0ca3a"
    "b81c64af2bdbe0ca7034b832d7cd7083e1828d05b642cd4a618204354884070d1828487080a6008151e486a20c409148"
    "24128902bbdcad367bb556a9d3dfeff95dcf6fbba667390a0983bfdeee569bc55eadd4e9f7fbfdaee7f86dd3b31c8d41"
    "421e8e0663a1789c8659148808e4e168305489c7691825fd10813c1c8c852af138cca2241f22104783b150259c8659b4"
    "270179381a8c55e2711a66493d44200f4763a14a3c4eb328094804f2683016aac4d3308b9278883c1c0dc642f1380db3"
    "282f0279381a0c55e2711a46493b44200f0763a14a3c0eb328e94704e2683016aa84d3308bea200179381a8c55e2711a"
    "6649bb08e4e1682c5489c7691625e510813c1a8c852af134cca2241f9187a3c158281ea76116c5210279381a0c550ab7"
    "59ecd55aa57ebfdff37b8edf764dcbd198240cfe76b95b6d166bad52a7dfdff3bb9ee3764dcf721414067fbd5dae368b"
    "bd5aabd3eff77b5ecff1dbae67391a9184c1de2e77abcd5ead55eaf4f77b7ed7f3dbaee9598ea530f8ebed6eb559ecd5"
    "4a9d7ebfdfef7a8edf363dcbd17824fcf576b95b2df66aad5227bfdff3bb8edf764dcfd168240cfe7ab95b6d167bad52"
    "a7dfeff3bb9ee3774dcf7254640cfe7abbdc6d167bb556a9dfeff7fc9ee3b75dd37234fa61f0b7cbdd6ab3586b953afd"
    "fe9edff51cb76b7a96232261f0d7dbe56ab3d8abb53afd7ebfe7f51cbfed7a96a3714818ec05eed01591482412b94356"
    "a84c911205ca9326434241468600fdf8f4d088c1b3a393330204ce8d4dcd04080b1018a02940404080210067cc941923"
    "260c982f5eb86cd19205cb952a54a6488902c5499321a120233f807e7c7a68b8e0d9d1c919d101e7c6a666828305080c"
    "d01418202000130067cc901923260c982f5db86cd192058b952a54a64889f2c4499321a1a0213f807e7c7a62b8e0d9d1"
    "c901d101e7c6a606828305080cd010182020800940b0b7cbdd6ab3576b953afdfd9edff5fcb66b7a96e39230f8ebed6e"
    "b559ecd54a9d7ebfdfef7a8edf363dcbd12814fe7abbdcad167bb556a993dfeff95dc76fbba6e7685412067fbddcad36"
    "8bbd56a9d3eff7f95dcff1bba66739fac7e0afb7cb058402a813007bb71be3bf0613904085ff7003492469e30aa64ec0"
    "b94b888efdc1a233686a1eccabdf9d66379927439ab09b854713a3f60ccb617fa86bd3d535b7a2eb2d77a25c7bd2a935"
    "12c548d0d5ba4e9bc6ed36ba2d8da608e21a20dd3122d93bd63bd83626d531d437ff7d99748c5e422ac2dc63f49249a8"
    "8ddba947bf05a00b10d615d0000028b52ffd208cfd020062051219b0271d0cc3308cb018788011d5cdf6611bb12d5b92"
    "4c4a29658c85c2ca78aa47c6d32380c6cfd4230d3fc4ad70f354e0e52a6679798a3938998a99f8d9e14538198b29f818"
    "8b19080052660332669e6ed5d83b050629401b269425cb00000a630a0508b00950000a1008b0091209080010de1218d0"
    "e85750000a1008a00622090a017712017a18c00c50010a1208c007120b081410acbb01188090bf0550010a220884081a"
    "1b09000000000000f83f110000000000be9240190000000018d42241500186010028b52ffd20d5d50500640a080310f3"
    "0c1a0d0803109d0118eb0a206b28b0092225080c1204010203041a0269641a056c6162656c1a046e696e741a046e666c"
    "742000280030002208080407040630b0093a0508b00950003a1008b0091209080010de1218d0e857a00622090a017712"
    "017a18c00c50013a1208c007120b081410acbb01188090bf0550013a220884081a1b0900f83f1100be92401900000000"
    "18d42241500140904e48016205322e332e30070020087157acd930c002ca81c2be45d90308c601100518808004220200"
    "0c2868300682f403034f524318"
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
    var p = alloc[UInt8](len(b) + 1)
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
    var out_len = alloc[UInt64](1)
    var buf = alloc[UInt8](CAP)
    var rc = lib.call["komira_last_error", Int32](ctx, buf, UInt64(CAP), out_len)
    _expect(rc == 0, "komira_last_error returned " + String(rc))
    var text = List[UInt8]()
    for i in range(Int(out_len[0])):
        text.append(buf[i])
    buf.free()
    out_len.free()
    return text^


def _call(
    lib: OwnedDLHandle, ctx: Int, arg: Int, arg_len: UInt64, buf: Int, cap: UInt64, out_len: Int
) raises -> Int32:
    return lib.call["komira_orc_binding", Int32](ctx, arg, buf, cap, out_len)


def _check_protocol(
    lib: OwnedDLHandle, ctx: Int, arg: Int, arg_len: UInt64, want: String
) raises -> List[UInt8]:
    # The two-call protocol on a good input: a probe, a buffer one byte short,
    # an exact buffer and a larger one. Returns the bytes.
    # SAFETY: allocated here and freed below; the library writes the 8 bytes of
    # `out_len` and at most `cap` bytes of `buf`, where cap is what is passed.
    var out_len = alloc[UInt64](1)
    var buf = alloc[UInt8](CAP)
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
    buf.free()
    out_len.free()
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
    var out_len = alloc[UInt64](1)
    var buf = alloc[UInt8](CAP)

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
    buf.free()
    out_len.free()


def _last_error_text(lib: OwnedDLHandle, ctx: Int) raises -> String:
    return String(from_utf8=Span(_last_error(lib, ctx)))


def main() raises:
    var lib = OwnedDLHandle(LIB)
    var good = _write_bytes(String("t.orc"), _from_hex(String(_FILE_HEX)))
    var good_c = _cstr(good)
    var missing_c = _cstr(String("/no/such/file.orc"))
    var ctx = lib.call["komira_ctx_new", Int]()
    _expect(ctx != 0, "komira_ctx_new returned NULL")
    _check_refusals(lib, ctx, good_c, UInt64(0), missing_c, UInt64(0))

    # A text file is not ORC: refused at step bind (2) with the footer
    # message, which names the path.
    var text = _write_text(String("t.txt"), String("not an orc file at all\n"))
    var out_len = alloc[UInt64](1)
    var buf = alloc[UInt8](CAP)
    var rc = _call(lib, ctx, _cstr(text), UInt64(0), Int(buf), UInt64(CAP), Int(out_len))
    _expect(rc == -3, "a text file returned " + String(rc) + ", want -3")
    _expect(
        _last_error_text(lib, ctx).startswith("SQL bind error: read_orc('" + text + "') cannot read the file's footer: "),
        "a text file's last error is not the footer message",
    )
    _expect(lib.call["komira_last_error_step", Int32](ctx) == 2, "the refusal is not at step bind")
    buf.free()
    out_len.free()

    var bytes = _check_protocol(lib, ctx, good_c, UInt64(0), good)
    _expect(_contains(bytes, String("komira.orc")), "the binding does not name the ORC kind")
    for name in [String("id"), String("label"), String("nint"), String("nflt")]:
        _expect(_contains(bytes, name), "the binding does not name the column " + name)
    lib.call["komira_ctx_free", NoneType](ctx)
    print("ok")
