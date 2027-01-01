# =============================================================================
# THE MIXED FOLD'S STRING MIN/MAX COSTS NOTHING PER ROW.
# =============================================================================
#
# ★ WHAT THIS GUARDS IS A MEMORY PROPERTY — A VALUE TEST CANNOT SEE IT. The
#   mixed off-cell fold (`agg_mixed_cd_fold.fold_mixed_count_distinct_over_batch`
#   and its batch-list spelling) answers a `min(<varchar>)` beside another
#   aggregate. A fold that kept every string it saw — a STAGING COPY before
#   folding,
#
#       var svals = List[String](capacity=max(n_rows, 1))
#       for r in range(n_rows): svals.append(sa_in.get(r))
#
#   or a per-group list of the values met — would give the same answers and
#   would not answer at benchmark scale: `StringArray.get` returns an OWNED
#   `String` (24 B of struct plus its own heap payload), so it would hold ONE
#   HEAP STRING PER INPUT ROW per string aggregate: tens of millions of Strings
#   for a few million groups on a large leaf.
#
#   The per-GROUP accumulator is the cheap half, and it is all the fold keeps:
#   a RETAINED ROW INDEX per (group, agg), 8 B, rendered to a `String` exactly
#   once per group at emit, read in place through the zero-copy shared column.
#
# ============================ WHAT PROVES WHAT ===============================
#
# ⭐ §1 IS THE ONE THAT SEES PER-ROW STATE, AND IT IS A MEMORY ASSERTION.
#   Every value in §2 is answered identically by a fold that keeps every
#   string; the only observable that separates them is the process's peak RSS
#   (komira has no allocation counter for the fold's buffers, and the Mojo
#   runtime's allocator exports none a test could read). §1 folds the SAME
#   node over 1, 2 and 4 copies of one resident batch and
#   asserts that the peak grows by less than one machine word per ADDED row —
#   a SLOPE, not a ratio between two different nodes. Why a slope over a node
#   that allocates nothing per row cannot flip on allocator noise is derived
#   in §1's header.
#
# ⛔ AND A FLAT READING IS NOT A PASS BY ITSELF. `0 < bound` holds on a
#   platform whose `ru_maxrss` never moves, so §1 ends with a CALIBRATOR that
#   keeps one `String` per row — the per-row state the subject must not have —
#   and asserts the same instrument sees it ABOVE the bound. A fixture too
#   small for this platform, or a reading that does not move, turns this test
#   RED, never green.
#
# ⚠ §2 IS NOT A DUPLICATE OF THE VALUE COVERAGE. It pins the four cases a
#   BYTE-SPAN compare gets wrong if written carelessly, which a
#   `String`-to-`String` compare could not get wrong:
#     * an EMPTY STRING is a VALUE — it is the min of any group holding it, and
#       "best is empty" may never stand in for "nothing was seen";
#     * a NULL and a `''` are THE SAME ZERO-LENGTH SPAN in Arrow, told apart
#       only by the validity bitmap, so the null test must precede the compare;
#     * a strict PREFIX (`"abc"` vs `"abcd"`), IN BOTH ARRIVAL ORDERS — a
#       length-blind memcmp over the shorter length calls them EQUAL and keeps
#       whichever it saw first, and a tie-break with the wrong SENSE is correct
#       in one order and wrong in the other, so one ordering cannot see it;
#     * UNSIGNED byte order — `"z"` (0x7A) sorts BEFORE `"\xC3\xA9"` (U+00E9).
#       Read as SIGNED bytes 0xC3 is -61 and the answer inverts.
#
# ⚠ §3 is the CEILING: `mixed_offcell_row_ceiling_for_schema` must not give a
#   node whose MIN/MAX reads a STRING column a lower number (such as the
#   all-CD fold's 8,000,000), because the only thing that would justify one is
#   the per-row staging this fold does not do.
#
# ⛔ WHAT THIS TEST DOES NOT CLAIM. It does not run any benchmark query, at any
#   scale, and it makes no statement about a benchmark corpus or its coverage
#   verdict. It measures ONE process's peak RSS over in-memory batches.
#
# ============================ WHAT EACH PART CATCHES =========================
#
# This file names no symbol a staging fold would lack. A fold that keeps an
# owned `String` per row it reads (staged before the fold, or kept per group)
# fails §1's slope assertion: it adds at least 2 x 56 B per row against a bound
# of 8. An 8,000,000 ceiling for a string node fails §3. §2 cannot see either,
# by construction: keeping strings never changes an answer.
#
# Encapsulation (pointer rules): the ONE `Pointer` here is the
#   `getrusage` FFI scratch buffer in `_peak_rss_units`, module-internal, never
#   in a public signature, with its own SAFETY comment. No wildcard-origin
#   FIELD, no `unsafe_from_address`, no `take_pointee`.
# =============================================================================

from std.collections import List, Optional
from std.ffi import external_call
from std.memory.alloc import unsafe_alloc
from std.sys.info import CompilationTarget
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from arrow.arrow_types import ArrowType
from arrow.bitmap import Bitmap
from byte_buffer.heap_region import HeapRegion
from byte_buffer.owned_aligned_buffer import OwnedAlignedBuffer
from arrow.column import Column
from arrow.primitive_array import PrimitiveArray
from arrow.string_array import StringArray
from arrow.schema import (
    Field, RecordBatch, RecordBatchBuilder, Schema, SchemaBuilder,
)
from containers.slab import Slab
from plan_expr.expr import Expr
from plan_expr.agg_expr import (
    AggExpr, AGG_COUNT, AGG_COUNT_DISTINCT, AGG_MAX, AGG_MIN,
)
from plan_ir.logical_plan import (
    AggExprArray, ExprArray, LogicalPlan, SOURCE_PARQUET,
)
from plan_ir.logical_plan_variants import AggregateData

from dispatch_agg_folds.agg_mixed_cd_fold import (
    fold_mixed_count_distinct_over_batch,
    fold_mixed_count_distinct_over_batches,
    mixed_offcell_row_ceiling_for_schema,
    mixed_offcell_servable_for_schema,
)


# =============================================================================
# Peak RSS — `getrusage(RUSAGE_SELF).ru_maxrss`.
# =============================================================================
def _peak_rss_units() -> Int:
    """The process's peak resident-set high-water mark, in whatever unit this
    platform's `ru_maxrss` uses (BYTES on Darwin, KILOBYTES on Linux);
    `_peak_rss_bytes` converts it.

    Field offset: `struct rusage` opens with two `struct timeval` (two 64-bit
    words each on every 64-bit target here), so `ru_maxrss` — a `long` — sits at
    byte offset 32 on both glibc/x86-64 and Darwin/arm64.

    Returns:
        `ru_maxrss`, or 0 if the call failed — which §1 treats as a REFUSAL, not
        as a passing measurement.
    """
    # SAFETY: FFI carve-out. A 256-byte scratch buffer (`struct rusage` is 144 B
    # on both platforms) owned for the duration of this call, written only by
    # the kernel, read at ONE fixed offset, and freed before return. The pointer
    # does not escape and appears in no signature.
    var buf = unsafe_alloc[UInt8](256)
    for i in range(256):
        buf[i] = UInt8(0)
    var rc = external_call["getrusage", Int32](
        Int32(0), buf.unsafe_bitcast[Int64]()
    )
    var out = 0
    if Int(rc) == 0:
        out = Int(buf.unsafe_bitcast[Int64]()[4])
    buf.unsafe_free()
    return out


def _peak_rss_bytes() -> Int:
    """`_peak_rss_units` in BYTES. §1's bound is a number of bytes per row, so
    unlike a ratio of two readings it needs the unit: Darwin reports bytes,
    Linux (glibc) kilobytes."""
    var units = _peak_rss_units()
    comptime if CompilationTarget.is_macos():
        return units
    else:
        return units * 1024


# =============================================================================
# Plan helpers.
# =============================================================================
def _placeholder_child(imm schema: Schema) raises -> LogicalPlan:
    return LogicalPlan.scan(
        String("dummy.parquet"), SOURCE_PARQUET, schema.copy()
    )


def _agg(var aggs: AggExprArray, imm schema: Schema) raises -> AggregateData:
    """`SELECT k, <aggs...> FROM t GROUP BY k` over a schema."""
    var keys = ExprArray()
    keys.append(Expr.col_ref(String("k")))
    var child = _placeholder_child(schema)
    return AggregateData(keys^, aggs^, child^)


def _one(func: UInt8, column: String, name: String) raises -> AggExpr:
    return AggExpr(
        func, Optional[Expr](Expr.col_ref(column)), Optional[String](name)
    )


def _count_star(name: String) raises -> AggExpr:
    return AggExpr(AGG_COUNT, Optional[Expr](None), Optional[String](name))


# =============================================================================
# §1 — THE MEMORY OBSERVABLE: THE PEAK'S SLOPE IN ROWS.
# =============================================================================
#
# THE SUBJECT is `SELECT count(*), min(s), max(s) FROM t` — the mixed fold's
# string MIN/MAX beside a fixed-cell COUNT(*), with NO GROUP BY, folded over a
# batch list of 1, then 2, then 4 Arc-shared copies of ONE resident batch of
# `_BATCH_ROWS` rows. The rows grow; the resident bytes do not (a shared copy
# is a refcount bump, `Column.share`).
#
# ⭐ WHY THIS CANNOT FLIP ON ALLOCATOR NOISE. Between two readings of the
# monotone high-water mark, the mark can rise by at most the bytes the process
# newly touches in that interval, and those are at most the bytes it newly
# allocates (plus page rounding). So:
#
#   * A CORRECT FOLD of this node allocates NOTHING PER ROW. `COUNT(*)` reads no
#     column; each string aggregate shares the column (`share_as_string`) and
#     keeps one packed row per (group, aggregate); with no GROUP BY there is no
#     key column to extract. What it allocates per call — the plan and slot
#     lists, a 1,024-slot probe table (8 KiB), one group's slot entries, the
#     one-row output — is tens of KiB and does not depend on the row count.
#     Its rise between two readings is therefore a CONSTANT, however the
#     allocator places its arenas, pages and caches. (A GROUP BY node would
#     not do: its key extraction costs 25 B per row on a correct fold — an
#     8 B copy of the key column, then an 8 B value, an 8 B hash and a 1 B
#     null flag per row (`_cd_extract_native_key_col`) — the same order as
#     what is being caught, and its allocator-dependent placement
#     is exactly the noise a ratio between two such nodes missed by.)
#
#   * A FOLD THAT KEEPS EVERY STRING IT SAW holds, at its peak, one owned
#     `String` per row per string aggregate: 24 B of struct in a `List` plus
#     the heap payload of a `_STR_LEN`-byte value (at least 32 B) — at least
#     56 B per row per aggregate, 112 B per row for this node's two. The
#     high-water after a k-batch fold is at least the resident fixture plus
#     that live set, and the high-water before it is at most the fixture plus
#     the previous fold's live set plus the constant above, so its rise per
#     ADDED row is at least 112 B less the constant spread over the added rows.
#     Nothing large is freed before the first reading (the fixture is written
#     straight into its Arrow buffers and wrapped without a copy,
#     `Column.from_string_shared`), so no freed-but-resident memory can
#     absorb the kept strings unseen.
#
# THE BOUND, `_BOUND_BYTES_PER_ROW` = 8: ONE MACHINE WORD PER ADDED ROW, the
# cheapest per-row state there is (a row index). It sits 14x under the cost it
# is aimed at (112 B/row), and over the smallest step (1 -> 2 batches,
# `_BATCH_ROWS` added rows) it allows a constant of 8 MB — four 2 MiB huge
# pages, against the correct fold's tens of KiB. The kept strings' rise over
# that step is about 112 MB, fifty-odd huge pages: many times the allocator's
# page granularity.
#
# ⚠ `_BATCH_ROWS` IS NOT ARBITRARY. Shrinking it shrinks the step's allowance
# for the constant (`_BOUND_BYTES_PER_ROW * _BATCH_ROWS`) toward page
# granularity; growing it only costs memory (the calibrator's peak is about
# 2 x `_BATCH_ROWS` x 56 B over the 36 B/row fixture).
#
# 32 ASCII bytes per value. ⚠ NOT SHORTER: the payload is part of the per-row
# cost the bound is aimed at, and a value short enough to live inline in the
# `String` would remove it.
comptime _BATCH_ROWS: Int = 1_000_000
comptime _STR_LEN: Int = 32
comptime _BOUND_BYTES_PER_ROW: Int = 8


def _scrambled(r: Int) -> Int:
    """Row `r`'s 7-digit value: a scrambled row index, so the min and max are
    a real fold rather than the first and last row."""
    return (r * 7919) % 10_000_000


def _expected_value(x: Int) -> String:
    """The fixture's value for digits `x`, built the way the fixture writes
    it: 'v', 7 decimal digits, then '.' to `_STR_LEN` bytes. The ORACLE for
    §1's min and max — it does not go through the engine."""
    var s = String("v")
    var d = 1_000_000
    for _p in range(7):
        s += String((x // d) % 10)
        d //= 10
    for _q in range(_STR_LEN - 8):
        s += String(".")
    return s


def _string_schema() raises -> Schema:
    var sb = SchemaBuilder()
    sb.add_field(Field(String("s"), ArrowType.STRING, False))
    return sb.build()


def _string_batch_fixture() raises -> RecordBatch:
    """One `s` STRING column (non-null) of `_BATCH_ROWS` values, `_STR_LEN`
    bytes each.

    ⛔ WRITTEN STRAIGHT INTO THE TWO ARROW BUFFERS, AND THAT IS PART OF THE
    INSTRUMENT. A `List[String]` (`from_strings`) or a pair of `List`s
    (`from_buffers`, which copies them) would be FREED here, and freed memory
    the allocator keeps resident can take a later allocation without raising
    the high-water mark — the kept strings §1 is aimed at would be partly
    absorbed. `from_string_shared` adopts the buffers without a copy, so the
    only bytes resident at §1's first reading are the ones that stay live."""
    var data_len = _BATCH_ROWS * _STR_LEN
    var offs = OwnedAlignedBuffer((_BATCH_ROWS + 1) * 4)
    var data = OwnedAlignedBuffer(data_len)
    offs.write_i32_le_at(0, Int32(0))
    for r in range(_BATCH_ROWS):
        var base = r * _STR_LEN
        var x = _scrambled(r)
        data.write_u8_at(base, UInt8(118))  # 'v'
        var d = 1_000_000
        for p in range(7):
            data.write_u8_at(base + 1 + p, UInt8(48 + (x // d) % 10))
            d //= 10
        for q in range(8, _STR_LEN):
            data.write_u8_at(base + q, UInt8(46))  # '.'
        offs.write_i32_le_at((r + 1) * 4, Int32((r + 1) * _STR_LEN))
    var sarr = StringArray[HeapRegion](
        offsets=offs^,
        data=data^,
        validity=Optional[Bitmap[HeapRegion]](None),
        length=_BATCH_ROWS,
        data_length=data_len,
        null_count=0,
    )
    var rbb = RecordBatchBuilder.with_capacity(1)
    rbb.add_column(Column.from_string_shared(sarr^))
    return rbb.build(_string_schema())


def _shared_copies(imm src: RecordBatch, n: Int) raises -> Slab[RecordBatch]:
    """A batch list of `n` batches, each Arc-SHARING `src`'s one column: `n` x
    `_BATCH_ROWS` rows to fold, over the bytes of ONE batch."""
    var out = Slab[RecordBatch]()
    for _ in range(n):
        var rbb = RecordBatchBuilder.with_capacity(1)
        rbb.add_column(src.column_at(0).share())
        var b = rbb.build(_string_schema())
        out.append(b^)
    return out^


def _string_minmax_node(imm schema: Schema) raises -> AggregateData:
    """`SELECT count(*), min(s), max(s) FROM t` — no GROUP BY, so the fold has
    no key column to extract and a correct one allocates nothing per row."""
    var aggs = AggExprArray()
    aggs.append(_count_star(String("c")))
    aggs.append(_one(AGG_MIN, String("s"), String("mn")))
    aggs.append(_one(AGG_MAX, String("s"), String("mx")))
    var child = _placeholder_child(schema)
    return AggregateData(ExprArray(), aggs^, child^)


def _fold_and_check(
    imm node: AggregateData,
    imm batches: Slab[RecordBatch],
    imm want_min: String,
    imm want_max: String,
) raises:
    """Fold `node` over `batches` and check the one row it answers: every row
    of every batch counted (a declined or short fold measured nothing), and the
    min and max the generator's own oracle gives."""
    var out_opt = fold_mixed_count_distinct_over_batches(node, batches)
    assert_true(out_opt.__bool__(), "the string MIN/MAX node must be served")
    var out = out_opt.take()
    assert_equal(out.num_rows(), 1)
    assert_equal(
        Int64(out.column_as_primitive_int64(0).get(0)),
        Int64(len(batches) * _BATCH_ROWS),
        "count(*) counts every row of every batch",
    )
    assert_equal(out.column_as_string(1).get(0), want_min)
    assert_equal(out.column_as_string(2).get(0), want_max)


def _keep_every_string(imm batches: Slab[RecordBatch]) raises -> Int:
    """THE CALIBRATOR: one owned `String` per row of `batches`, all alive at
    once — the per-row state of ONE string aggregate that kept every value it
    saw. Returns how many it kept."""
    var kept = List[String]()
    for b in range(len(batches)):
        var sa = batches[b].column_at(0).share_as_string()
        for r in range(len(sa)):
            kept.append(sa.get(r))
    return len(kept)


def test_a_string_minmax_adds_no_peak_rss_per_row() raises:
    """⭐ THE FLATNESS ASSERTION. Folding `count(*), min(s), max(s)` over 2x
    and then 4x the rows must raise the peak by less than
    `_BOUND_BYTES_PER_ROW` per added row.
    A fold that keeps every string it saw adds at least 112 B per row here.

    ⛔ ORDER: `ru_maxrss` is a monotone high-water, so the subject runs first,
    in growing row counts, and the calibrator — which raises the mark by far
    the most — runs last. And this test stays FIRST in the file: a larger
    test before it would leave a mark the calibrator might not clear, which
    fails the anti-vacuity guard (red, never a silent pass)."""
    var fixture = _string_batch_fixture()
    var node = _string_minmax_node(fixture.schema)
    assert_true(
        mixed_offcell_servable_for_schema(node, fixture.schema),
        "precondition: a 0-key STRING MIN/MAX beside count(*) IS served here",
    )

    # The oracle, from the generator's formula: values are fixed-width, so
    # their byte order is the order of their digits.
    var lo = _scrambled(0)
    var hi = _scrambled(0)
    for r in range(_BATCH_ROWS):
        var x = _scrambled(r)
        if x < lo:
            lo = x
        if x > hi:
            hi = x
    var want_min = _expected_value(lo)
    var want_max = _expected_value(hi)

    var one = _shared_copies(fixture, 1)
    var two = _shared_copies(fixture, 2)
    var four = _shared_copies(fixture, 4)

    var h0 = _peak_rss_bytes()
    assert_true(h0 > 0, "the getrusage read must work on this platform")

    # THE SUBJECT, at three row counts. The 1-batch fold also takes every
    # first-call cost; the slopes are read from its mark onward.
    _fold_and_check(node, one, want_min, want_max)
    var h1 = _peak_rss_bytes()
    _fold_and_check(node, two, want_min, want_max)
    var h2 = _peak_rss_bytes()
    _fold_and_check(node, four, want_min, want_max)
    var h4 = _peak_rss_bytes()

    # THE CALIBRATOR, last: one kept String per row at 1 and then 2 batches.
    assert_equal(_keep_every_string(one), _BATCH_ROWS)
    var c1 = _peak_rss_bytes()
    assert_equal(_keep_every_string(two), 2 * _BATCH_ROWS)
    var c2 = _peak_rss_bytes()

    print(
        "[string-minmax-flat] rows per batch=", _BATCH_ROWS,
        " peak bytes: start=", h0, " 1 batch=", h1, " 2 batches=", h2,
        " 4 batches=", h4, " | calibrator 1 batch=", c1, " 2 batches=", c2,
        " | rise per added row (B): subject 1->2=",
        (h2 - h1) // _BATCH_ROWS, " subject 2->4=",
        (h4 - h2) // (2 * _BATCH_ROWS), " calibrator 1->2=",
        (c2 - c1) // _BATCH_ROWS,
        sep="",
    )

    # ⭐ THE FLATNESS ASSERTIONS — the ones a fold keeping strings fails. Each
    # step's rise stays under one machine word per added row.
    assert_true(
        h2 - h1 < _BOUND_BYTES_PER_ROW * _BATCH_ROWS,
        (
            "a STRING MIN/MAX must not keep per-row state: 1 -> 2 batches"
            " raised the peak by 8 B or more per added row"
        ),
    )
    assert_true(
        h4 - h2 < _BOUND_BYTES_PER_ROW * 2 * _BATCH_ROWS,
        (
            "a STRING MIN/MAX must not keep per-row state: 2 -> 4 batches"
            " raised the peak by 8 B or more per added row"
        ),
    )

    # ⭐ THE ANTI-VACUITY GUARD. The same instrument, over the same added rows,
    # must see one kept String per row ABOVE the bound — or the assertions
    # above discriminate nothing on this platform.
    assert_true(
        c2 - c1 >= _BOUND_BYTES_PER_ROW * _BATCH_ROWS,
        (
            "one kept String per row must raise the peak by at least the"
            " bound per added row, or this platform's peak RSS cannot see"
            " what §1 is aimed at"
        ),
    )

# =============================================================================
# §2 — THE VALUES A BYTE-SPAN COMPARE CAN GET WRONG.
# =============================================================================
#
# THE ORACLE IS NOT THIS ENGINE. Each group's answer is written out below by
# hand from SQL's own rules; the fixture is 14 rows so every expectation is
# readable in full.
#
#   g=0  : "",  "abc", "abcd"        -> min "",    max "abcd"   (EMPTY is a VALUE)
#   g=1  : NULL, NULL                -> min NULL,  max NULL     (no value seen)
#   g=2  : "abc", NULL, "abcd"       -> min "abc", max "abcd"   (PREFIX)
#   g=3  : "", NULL                  -> min "",    max ""       (NULL != '')
#   g=4  : "z", "\xC3\xA9" (U+00E9)  -> min "z",   max "é"      (UNSIGNED bytes)
#   g=5  : "abcd", "abc"           -> min "abc", max "abcd"   (PREFIX, REVERSED)
#
# ⚠ g=5 IS NOT A DUPLICATE OF g=2, AND THE ASYMMETRY IS THE POINT. The length
# tie-break is consulted in a DIFFERENT DIRECTION depending on which operand the
# group met first: at g=2 the prefix arrives before its extension, at g=5 after
# it. A `_mix_str_row_is_before` that returned `la > lb` on the tie — or that
# dropped the tie-break only in the `else` arm — answers ONE of these two
# correctly and the other wrong, so a single ordering cannot see it.
# =============================================================================


def _value_fixture() raises -> RecordBatch:
    """14 rows, 6 groups, in FIRST-OCCURRENCE key order 0,1,2,3,4,5."""
    var keys: List[Int64] = [
        Int64(0), Int64(0), Int64(0),
        Int64(1), Int64(1),
        Int64(2), Int64(2), Int64(2),
        Int64(3), Int64(3),
        Int64(4), Int64(4),
        Int64(5), Int64(5),
    ]
    var vals: List[String] = [
        String(""), String("abc"), String("abcd"),
        String("X"), String("Y"),          # both NULL (see the note below)
        String("abc"), String("Z"), String("abcd"),
        String(""), String("Q"),
        String("z"), String("é"),
        String("abcd"), String("abc"),
    ]
    # ⚠ THE NULL ROWS' PAYLOADS ARE NOT STORED, AND THAT IS THE POINT.
    # `StringArray.from_strings_with_validity` gives a null row an
    # `(offset, length=0)` slot per Arrow's contract, so on the wire a NULL and
    # a genuine `''` ARE THE SAME ZERO-LENGTH SPAN — the validity bitmap is the
    # only thing that separates them. A fold that compares spans before testing
    # validity answers `''` for g=1 (whose values are all NULL) and cannot tell
    # g=3's real `''` from a null at all.
    var valid: List[Bool] = [
        True, True, True,
        False, False,
        True, False, True,
        True, False,
        True, True,
        True, True,
    ]
    var n = len(keys)
    var karr = PrimitiveArray[DType.int64].allocate(n)
    if True:
        # SAFETY: one pointer into an array of length `n`, alive for this
        # function, every index below `n`; it does not leave this scope.
        var kptr = karr._typed_ptr_mut()
        for r in range(n):
            kptr[r] = keys[r]
    var sarr = StringArray.from_strings_with_validity(vals, valid)

    var rbb = RecordBatchBuilder.with_capacity(2)
    rbb.add_column(Column.from_primitive[DType.int64](karr^))
    rbb.add_column(Column.from_string(sarr^))
    var sb = SchemaBuilder()
    sb.add_field(Field(String("k"), ArrowType.INT64, False))
    sb.add_field(Field(String("s"), ArrowType.STRING, True))
    return rbb.build(sb.build())


def test_string_minmax_values_empty_null_prefix_and_unsigned_order() raises:
    """`SELECT k, min(s), max(s), count(*) FROM t GROUP BY k` — every case a
    span compare gets wrong if the null test, the length tie-break or the byte
    signedness is written carelessly."""
    var batch = _value_fixture()
    var aggs = AggExprArray()
    aggs.append(_one(AGG_MIN, String("s"), String("mn")))
    aggs.append(_one(AGG_MAX, String("s"), String("mx")))
    aggs.append(_count_star(String("c")))
    var ad = _agg(aggs^, batch.schema)
    assert_true(
        mixed_offcell_servable_for_schema(ad, batch.schema),
        "precondition: a STRING MIN/MAX beside count(*) IS served here",
    )

    var out_opt = fold_mixed_count_distinct_over_batch(ad, batch)
    assert_true(out_opt.__bool__(), "the fold must serve this node")
    var out = out_opt.take()
    assert_equal(out.num_rows(), 6)
    assert_equal(out.num_columns(), 4)

    # ⭐ THE GROUP-ORDER CONTRACT: slots are assigned in FIRST-OCCURRENCE ROW
    # ORDER so a mixed node's group order matches the all-CD node's. A parallel
    # combine is exactly what would break this.
    var kc = out.column_as_primitive_int64(0)
    for g in range(6):
        assert_equal(Int64(kc.get(g)), Int64(g), "group order is first-occurrence")

    var mn = out.column_as_string(1)
    var mx = out.column_as_string(2)
    var cc = out.column_as_primitive_int64(3)

    # g=0 — the EMPTY STRING is a VALUE and it is the min.
    assert_false(mn.is_null(0), "g0 saw values, so min is not NULL")
    assert_equal(mn.get(0), String(""), "'' is a value and is the minimum")
    assert_equal(mx.get(0), String("abcd"))
    assert_equal(Int64(cc.get(0)), Int64(3))

    # g=1 — every value NULL: min and max are NULL, count(*) still counts.
    assert_true(mn.is_null(1), "a group with no non-null value emits NULL min")
    assert_true(mx.is_null(1), "a group with no non-null value emits NULL max")
    assert_equal(Int64(cc.get(1)), Int64(2))

    # g=2 — a strict PREFIX. A length-blind memcmp over min(len_a, len_b) calls
    # "abc" and "abcd" EQUAL and keeps whichever it met first.
    assert_equal(mn.get(2), String("abc"), "a prefix sorts BEFORE its extension")
    assert_equal(mx.get(2), String("abcd"))
    assert_equal(Int64(cc.get(2)), Int64(3))

    # g=3 — NULL vs ''. In Arrow both are the SAME zero-length span; only the
    # validity bitmap separates them. The group saw ONE value, and it is ''.
    assert_false(mn.is_null(3), "'' was seen, so the group is not NULL")
    assert_equal(mn.get(3), String(""))
    assert_false(mx.is_null(3))
    assert_equal(mx.get(3), String(""))
    assert_equal(Int64(cc.get(3)), Int64(2))

    # g=4 — UNSIGNED byte order. 'z' is 0x7A, 'é' (U+00E9) is 0xC3 0xA9. Read as
    # SIGNED bytes 0xC3 is -61 and both answers invert.
    assert_equal(mn.get(4), String("z"), "0x7A < 0xC3 under UNSIGNED byte order")
    assert_equal(mx.get(4), String("é"))
    assert_equal(Int64(cc.get(4)), Int64(2))

    # g=5 — the PREFIX again, with the operands met in the OPPOSITE order. The
    # group sees "abcd" FIRST, so MIN must be improved DOWN to "abc" by the
    # length tie-break and MAX must NOT be improved off "abcd" by it. g=2
    # exercises the other direction; neither ordering alone covers both arms.
    assert_equal(mn.get(5), String("abc"), "a later prefix still wins MIN")
    assert_equal(mx.get(5), String("abcd"), "a later prefix must not take MAX")
    assert_equal(Int64(cc.get(5)), Int64(2))


def test_string_min_and_max_disagree_on_the_same_column() raises:
    """⚠ A FOLD THAT KEPT ONE BEST PER (group, COLUMN) rather than per (group,
    AGGREGATE) answers this with min == max. Cheap, and it is the one structural
    property the retained-row representation could plausibly lose."""
    var batch = _value_fixture()
    var aggs = AggExprArray()
    aggs.append(_one(AGG_MAX, String("s"), String("mx")))
    aggs.append(_one(AGG_MIN, String("s"), String("mn")))
    aggs.append(_count_star(String("c")))
    var ad = _agg(aggs^, batch.schema)
    var out_opt = fold_mixed_count_distinct_over_batch(ad, batch)
    assert_true(out_opt.__bool__(), "the fold must serve this node")
    var out = out_opt.take()
    var mx = out.column_as_string(1)
    var mn = out.column_as_string(2)
    assert_equal(mx.get(0), String("abcd"))
    assert_equal(mn.get(0), String(""))
    assert_equal(mx.get(2), String("abcd"))
    assert_equal(mn.get(2), String("abc"))


# =============================================================================
# §3 — ONE CEILING FOR A STRING NODE AND A CD-ONLY NODE.
# =============================================================================


def test_a_string_offcell_node_clears_the_ClickBench_Q28_leaf() raises:
    """⭐ THE SECOND RED. A `mixed_offcell_row_ceiling_for_schema` that gave
    ANY node whose MIN/MAX reads a STRING column `_CD_FOLD_MAX_ROWS`
    (8,000,000) would fail here. Only per-row staging would justify that
    number, and the fold does none: the string aggregate costs nothing per row,
    so a node carrying one is bounded by exactly what the same node without it
    is bounded by.

    81,032,736 is the row count of ClickBench Q28's leaf (after `referer <>
    ''`). ⛔ This asserts the CEILING admits that row count. It does not run
    the query."""
    var batch = _value_fixture()
    var aggs = AggExprArray()
    aggs.append(_one(AGG_MIN, String("s"), String("mn")))
    aggs.append(_count_star(String("c")))
    var ad = _agg(aggs^, batch.schema)
    assert_true(
        mixed_offcell_servable_for_schema(ad, batch.schema),
        "precondition: the STRING MIN/MAX node IS one this fold serves",
    )
    assert_true(
        mixed_offcell_row_ceiling_for_schema(ad, batch.schema) >= 81_032_736,
        (
            "a STRING off-cell node must clear ClickBench Q28's 81,032,736-row"
            " leaf — it stages no per-row String that would justify an 8M"
            " cap"
        ),
    )


def test_a_string_node_and_a_cd_only_node_now_share_one_ceiling() raises:
    """⭐ AND THEY SHARE IT FOR A REASON, not by coincidence: NEITHER off-cell
    accumulator has a per-row term the other lacks. A CD
    pre-extracts 9 B/row; a STRING MIN/MAX pre-extracts nothing at all. Two
    numbers here would mean one of them is not derived from what it bounds."""
    var batch = _value_fixture()

    var s_aggs = AggExprArray()
    s_aggs.append(_one(AGG_MIN, String("s"), String("mn")))
    s_aggs.append(_count_star(String("c")))
    var s_ad = _agg(s_aggs^, batch.schema)

    var c_aggs = AggExprArray()
    c_aggs.append(_one(AGG_COUNT_DISTINCT, String("k"), String("cdk")))
    c_aggs.append(_count_star(String("c")))
    var c_ad = _agg(c_aggs^, batch.schema)

    assert_equal(
        mixed_offcell_row_ceiling_for_schema(s_ad, batch.schema),
        mixed_offcell_row_ceiling_for_schema(c_ad, batch.schema),
        (
            "the STRING arm stages no more per row than the CD-only arm, so"
            " one ceiling bounds both"
        ),
    )


def test_a_NUMERIC_minmax_node_is_still_not_this_folds_business() raises:
    """⛔ THE NUMERIC MIN/MAX STAYS WITH THE PARALLEL KERNEL, restated beside
    the ceiling. `min(<bigint>), count(*)` is an ordinary fixed-cell aggregate
    the PARALLEL kernel serves; the DType gate, not the ceiling, is what keeps
    it out, and a high ceiling must not make it reachable."""
    var batch = _value_fixture()
    var aggs = AggExprArray()
    aggs.append(_one(AGG_MIN, String("k"), String("min_k")))
    aggs.append(_count_star(String("c")))
    var ad = _agg(aggs^, batch.schema)
    assert_false(
        mixed_offcell_servable_for_schema(ad, batch.schema),
        "a numeric-only MIN/MAX node is NOT servable here",
    )
    assert_false(
        fold_mixed_count_distinct_over_batch(ad, batch).__bool__(),
        "and the fold itself — the last word — still refuses it",
    )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
