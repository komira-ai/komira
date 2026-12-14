"""komira._lib: the checks before the library is used, and every way a call's
refusal is read, against stand-in libraries built for this test.

What it holds:
- a library that cannot be opened is LIBRARY_NOT_LOADED, with the loader's own
  message; one with no komira_abi_version, one at ABI 1.10 and one that lacks a
  call are LIBRARY_VERSION_UNSUPPORTED, naming the version and the call; every
  ABI version from major 1 minor 11 up is accepted, and a negative one, another
  major or an older minor is refused;
- the CPU check reads the flags every processor lists, names the x86-64-v3
  flags missing in the order the Python package names them, and refuses a file
  it cannot read;
- an option below 1 and a string with a NUL byte are ARGUMENT_INVALID, and each
  step number has its name;
- a NULL context is CONTEXT_NOT_CREATED with each call's fixed message;
- a refusal takes its message, code and step from the three last-error calls,
  and its stage from them; a text that cannot be read (either call failing, the
  length changing) or an empty one gives a message naming the call and status;
- a refused plan raises the library's refusal at its step's stage, and an
  answer that cannot be read is RESULT_NOT_READ at stage RUNTIME;
- a Parquet source's bytes are read by the two-call protocol (some bytes, or
  none); its refusal at either call is the library's, and a length that changes
  between the calls is RESULT_NOT_READ at stage BIND;
- a CSV and a JSON binding's bytes are read by the same protocol, and their
  refusals name their call;
- the calls of a `files` source (komira_credential_add, _set and _seal,
  komira_bind_source) answer their id or raise the library's refusal naming
  their call; komira_bound_source's bytes are read by the two-call protocol as
  a Parquet source's are, with the same three refusals;
- a frame over a `files` source on a library older than ABI 1.15 is refused
  naming komira_bound_source and 1.15 before any call that seals or binds is
  made (LIBRARY_VERSION_UNSUPPORTED at stage SETUP);
- a frame reads its source, refusing bytes that are not a WireParquetSource,
  or for CSV and JSON not a WireScanBinding (RESULT_NOT_READ at stage BIND),
  then runs its plan, raising the plan's refusal.

The stand-ins are staged at `standin/<name>.lib` (the same file name on Linux
and macOS: the loader does not read the extension).
"""

from std.ffi import OwnedDLHandle
from std.os import getenv
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from komira._lib import (
    Library,
    bind_source,
    bound_source,
    credential_add,
    credential_seal,
    credential_set,
    c_string,
    check_abi_version,
    check_cpu_flags,
    check_option,
    csv_binding,
    json_binding,
    missing_cpu_flags,
    new_context,
    open_library,
    parquet_source,
    refusal,
    run_plan,
    step_name,
    x86_64_v3_flags,
)
from komira._plan import Verb
from komira._run import CSV, NDJSON, Scan, files_scan, parquet_scan, run_frame
from komira.files import files
from komira_error import KomiraError, Stage

comptime _MODES = "standin/modes.lib"


def _scratch() raises -> String:
    var d = getenv("TEST_TMPDIR", "")
    if d == "":
        raise Error("TEST_TMPDIR is not set; the test runner sets it")
    return d


def _write(path: String, text: String) raises:
    with open(path, "w") as f:
        f.write(text)


def _open_refusal(path: String) -> KomiraError:
    try:
        _ = open_library(path)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, path + " was not refused")


def test_a_missing_library_is_not_loaded() raises:
    var e = _open_refusal("standin/absent.lib")
    var loader = String("")
    try:
        _ = OwnedDLHandle("standin/absent.lib")
    except le:
        loader = String(le)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
    assert_equal(String(e), "cannot open libkomira at standin/absent.lib: " + loader)
    assert_false(Bool(e.status))


def test_a_library_without_the_version_call_is_refused() raises:
    var e = _open_refusal("standin/not_komira.lib")
    assert_equal(e.code.value(), "LIBRARY_VERSION_UNSUPPORTED")
    assert_equal(String(e), "the library at standin/not_komira.lib has no komira_abi_version, so it is not libkomira")


def test_an_older_library_is_refused() raises:
    var e = _open_refusal("standin/old_abi.lib")
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "LIBRARY_VERSION_UNSUPPORTED")
    assert_equal(String(e), "libkomira at standin/old_abi.lib has ABI version 1.10; this package needs 1.11 or a later 1.x")


def test_a_library_missing_a_call_is_refused() raises:
    var e = _open_refusal("standin/partial.lib")
    assert_equal(e.code.value(), "LIBRARY_VERSION_UNSUPPORTED")
    assert_equal(String(e), "libkomira at standin/partial.lib has ABI version 1.11 and no symbol komira_ctx_new_with_options")


def _version_refusal(version: Int) -> String:
    try:
        check_abi_version("lib", version)
    except e:
        return String(e)
    return "accepted"


def test_the_abi_versions_accepted_and_refused() raises:
    assert_equal(_version_refusal(1011), "accepted")
    assert_equal(_version_refusal(1999), "accepted")
    assert_equal(_version_refusal(1010), "libkomira at lib has ABI version 1.10; this package needs 1.11 or a later 1.x")
    assert_equal(_version_refusal(2000), "libkomira at lib has ABI version 2.0; this package needs 1.11 or a later 1.x")
    assert_equal(_version_refusal(999), "libkomira at lib has ABI version 0.999; this package needs 1.11 or a later 1.x")
    assert_equal(_version_refusal(-1), "libkomira at lib reports ABI version -1, which is not major * 1000 + minor")


def test_the_cpu_flags_are_those_every_processor_lists() raises:
    var all = " ".join(x86_64_v3_flags())
    assert_equal(len(missing_cpu_flags("processor\t: 0\nflags\t\t: fpu " + all + "\n")), 0)
    var two = "flags\t: " + all + "\nvmx flags\t: none\nflags\t: " + all.replace(" avx2 ", " ").replace(" movbe", "") + "\n"
    var missing = missing_cpu_flags(two)
    assert_equal(", ".join(missing), "avx2, movbe")
    assert_equal(len(missing_cpu_flags("model name\t: none\n")), 15)
    assert_equal(len(missing_cpu_flags("")), 15)


def _cpu_refusal(path: String) -> KomiraError:
    try:
        check_cpu_flags(path)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "accepted")


def test_a_cpu_without_the_flags_is_refused() raises:
    var path = _scratch() + "/cpuinfo_v2"
    _write(path, "flags\t: pni ssse3 cx16 sse4_1 sse4_2 popcnt lahf_lm\n")
    var e = _cpu_refusal(path)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "CPU_UNSUPPORTED")
    assert_equal(
        String(e),
        "libkomira for Linux x86_64 needs an x86-64-v3 CPU (Haswell or newer); this CPU lacks avx, avx2, bmi1, bmi2, f16c, fma, abm, movbe (the flags "
        + path
        + " lists)",
    )


def test_a_cpu_with_the_flags_is_accepted() raises:
    var path = _scratch() + "/cpuinfo_v3"
    _write(path, "flags\t: " + " ".join(x86_64_v3_flags()) + "\n")
    assert_equal(String(_cpu_refusal(path)), "accepted")


def test_unreadable_cpu_flags_are_refused() raises:
    var path = _scratch() + "/no_cpuinfo"
    var e = _cpu_refusal(path)
    assert_equal(e.code.value(), "LIBRARY_NOT_LOADED")
    assert_true(
        String(e).startswith(
            "cannot read the CPU flags from " + path + ", so it is not known whether this CPU implements x86-64-v3, which libkomira for Linux x86_64 needs: "
        )
    )


def test_an_option_below_one_is_refused() raises:
    assert_equal(check_option("threads", None), 0)
    assert_equal(check_option("threads", 1), 1)
    assert_equal(check_option("memory_limit", 1 << 40), 1 << 40)
    var text = String("")
    var code = String("")
    try:
        _ = check_option("memory_limit", -5)
    except e:
        text = String(e)
        code = e.code.value()
    assert_equal(text, "memory_limit must be at least 1, not -5")
    assert_equal(code, "ARGUMENT_INVALID")


def test_a_c_string_ends_in_one_nul() raises:
    var b = c_string("query", "ab")
    assert_equal(len(b), 3)
    assert_equal(Int(b[2]), 0)
    assert_equal(len(c_string("query", "")), 1)
    var text = String("")
    try:
        _ = c_string("name", "a\0b")
    except e:
        text = String(e)
    assert_equal(text, "name holds a NUL byte")


def test_each_step_number_has_its_name() raises:
    assert_false(Bool(step_name(0)))
    assert_equal(step_name(1).value(), "parse")
    assert_equal(step_name(2).value(), "bind")
    assert_equal(step_name(3).value(), "optimize")
    assert_equal(step_name(4).value(), "lower")
    assert_equal(step_name(5).value(), "execute")
    assert_false(Bool(step_name(6)))


def _context_refusal(lib: Library, threads: Int, memory_limit: Int) -> KomiraError:
    try:
        _ = new_context(lib, threads, memory_limit)
    except e:
        return e^
    return KomiraError(Stage.RUNTIME, "a context was made")


def test_a_null_context_is_not_created() raises:
    var lib = open_library(_MODES)
    var e = _context_refusal(lib, 0, 0)
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "CONTEXT_NOT_CREATED")
    assert_equal(String(e), "komira_ctx_new returned NULL")
    e = _context_refusal(lib, 999, 64)
    assert_equal(e.code.value(), "CONTEXT_NOT_CREATED")
    assert_equal(String(e), "komira_ctx_new_with_options returned NULL for 999 workers and a budget of 64 bytes")


def test_the_options_reach_the_library() raises:
    var lib = open_library(_MODES)
    assert_equal(new_context(lib, 1234, 0), 1234)
    assert_equal(lib.version, 1011)
    assert_equal(lib.path, _MODES)


def test_a_refusal_reads_its_text_code_and_step() raises:
    var lib = open_library(_MODES)
    # step 1 (parse), the text, no code
    var e = refusal(lib, new_context(lib, 1, 0), "komira_plan_stream", -3)
    assert_true(e.stage == Stage.PARSE)
    assert_equal(String(e), "stand-in refusal")
    assert_false(Bool(e.code))
    assert_equal(e.step.value(), "parse")
    assert_equal(e.status.value(), -3)
    # no step, the code PLAN_WIRE_MALFORMED: PARSE from the code
    e = refusal(lib, new_context(lib, 100 + 1000, 0), "komira_plan_stream", -3)
    assert_true(e.stage == Stage.PARSE)
    assert_equal(e.code.value(), "PLAN_WIRE_MALFORMED")
    assert_false(Bool(e.step))
    # each step's stage
    assert_true(refusal(lib, new_context(lib, 2 + 1000, 0), "c", -3).stage == Stage.BIND)
    assert_true(refusal(lib, new_context(lib, 3 + 1000, 0), "c", -3).stage == Stage.OPTIMIZE)
    assert_true(refusal(lib, new_context(lib, 4 + 1000, 0), "c", -3).stage == Stage.PHYSICAL_PLAN)
    assert_true(refusal(lib, new_context(lib, 5 + 1000, 0), "c", -3).stage == Stage.RUNTIME)
    assert_true(refusal(lib, new_context(lib, 7 + 1000, 0), "c", -3).stage == Stage.SETUP)


def test_an_unreadable_last_error_names_the_call() raises:
    var lib = open_library(_MODES)
    var e = refusal(lib, new_context(lib, 10 + 2, 0), "komira_parquet_source", -3)
    assert_equal(String(e), "komira_parquet_source failed with status -3; its last error could not be read: komira_last_error returned status -2")
    assert_true(e.stage == Stage.BIND)
    assert_false(Bool(e.code))
    assert_equal(e.step.value(), "bind")
    e = refusal(lib, new_context(lib, 20 + 1000, 0), "komira_plan_stream", -3)
    assert_equal(String(e), "komira_plan_stream failed with status -3; its last error could not be read: komira_last_error changed its length between the two calls")
    assert_true(e.stage == Stage.SETUP)
    e = refusal(lib, new_context(lib, 40 + 1000, 0), "komira_plan_stream", -5)
    assert_equal(String(e), "komira_plan_stream failed with status -5; its last error could not be read: komira_last_error returned status -2 for a buffer of its own length")
    e = refusal(lib, new_context(lib, 200 + 1000, 0), "komira_plan_stream", -3)
    assert_equal(String(e), "komira_plan_stream failed with status -3; its last error could not be read: komira_last_error_code returned status -2")


def test_an_empty_last_error_names_the_call() raises:
    var lib = open_library(_MODES)
    var e = refusal(lib, new_context(lib, 30 + 5, 0), "komira_plan_stream", -3)
    assert_equal(String(e), "komira_plan_stream failed with status -3 and no message")
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.status.value(), -3)


def test_a_refused_call_raises_its_refusal() raises:
    var lib = open_library(_MODES)
    var e = _plan_refusal(lib, new_context(lib, 2, 0))
    assert_equal(String(e), "stand-in refusal")
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.status.value(), -3)
    e = _plan_refusal(lib, new_context(lib, 5, 0))
    assert_equal(String(e), "stand-in refusal")
    assert_true(e.stage == Stage.RUNTIME)


def test_an_answer_that_cannot_be_read_is_result_not_read() raises:
    var lib = open_library(_MODES)
    var e = _plan_refusal(lib, new_context(lib, 1000, 0))
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_equal(e.status.value(), 0)
    assert_equal(String(e), "the result could not be read: from_arrow_c_stream: stream is already released")


def _plan_refusal(lib: Library, ctx: Int) -> KomiraError:
    try:
        _ = run_plan(lib, ctx, List[UInt8]())
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_refused_plan_raises_its_refusal() raises:
    var lib = open_library(_MODES)
    var e = _plan_refusal(lib, new_context(lib, 3, 0))
    assert_equal(String(e), "stand-in refusal")
    assert_true(e.stage == Stage.OPTIMIZE)
    assert_equal(e.status.value(), -3)
    e = _plan_refusal(lib, new_context(lib, 1000, 0))
    assert_true(e.stage == Stage.RUNTIME)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_equal(String(e), "the result could not be read: from_arrow_c_stream: stream is already released")


def _source_refusal(lib: Library, ctx: Int, path: String) -> KomiraError:
    try:
        _ = parquet_source(lib, ctx, path)
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_parquet_source_is_read_by_the_two_call_protocol() raises:
    var lib = open_library(_MODES)
    var bytes = parquet_source(lib, new_context(lib, 10000, 0), "t.parquet")
    assert_equal(String(from_utf8_lossy=Span(bytes)), "abc")
    assert_equal(len(parquet_source(lib, new_context(lib, 30000, 0), "t.parquet")), 0)


def test_a_parquet_source_refusal_is_raised() raises:
    var lib = open_library(_MODES)
    var e = _source_refusal(lib, new_context(lib, 2, 0), "t.parquet")
    assert_equal(String(e), "stand-in refusal")
    assert_true(e.stage == Stage.BIND)
    e = _source_refusal(lib, new_context(lib, 40000 + 2, 0), "t.parquet")
    assert_equal(String(e), "stand-in refusal")
    assert_equal(e.status.value(), -2)
    e = _source_refusal(lib, new_context(lib, 20000, 0), "t.parquet")
    assert_equal(String(e), "komira_parquet_source changed its length between the two calls")
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    e = _source_refusal(lib, new_context(lib, 10000, 0), "t\0.parquet")
    assert_equal(String(e), "path holds a NUL byte")
    assert_equal(e.code.value(), "ARGUMENT_INVALID")


def _binding_refusal(lib: Library, ctx: Int, csv: Bool) -> KomiraError:
    try:
        if csv:
            _ = csv_binding(lib, ctx, "t.csv", UInt8(ord(",")), True)
        else:
            _ = json_binding(lib, ctx, "t.ndjson")
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_csv_and_json_bindings_are_read_by_the_two_call_protocol() raises:
    var lib = open_library(_MODES)
    var ctx = new_context(lib, 10000, 0)
    assert_equal(String(from_utf8_lossy=Span(csv_binding(lib, ctx, "t.csv", UInt8(ord(";")), False))), "abc")
    assert_equal(String(from_utf8_lossy=Span(json_binding(lib, ctx, "t.ndjson"))), "abc")
    var e = _binding_refusal(lib, new_context(lib, 30, 0), True)
    assert_equal(String(e), "komira_csv_binding failed with status -3 and no message")
    e = _binding_refusal(lib, new_context(lib, 30, 0), False)
    assert_equal(String(e), "komira_json_binding failed with status -3 and no message")
    e = _binding_refusal(lib, new_context(lib, 20000, 0), True)
    assert_equal(String(e), "komira_csv_binding changed its length between the two calls")
    assert_equal(e.code.value(), "RESULT_NOT_READ")


def _scan_refusal(lib: Library, ctx: Int, var scan: Scan) -> KomiraError:
    try:
        _ = run_frame(lib, ctx, scan, List[Verb]())
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_csv_or_json_frame_refuses_bytes_that_are_not_a_binding() raises:
    var lib = open_library(_MODES)
    var e = _scan_refusal(lib, new_context(lib, 10000, 0), Scan("/t.csv", CSV, UInt8(ord(",")), True))
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_true(String(e).startswith("komira_csv_binding answered bytes that are not a WireScanBinding: "), String(e))
    e = _scan_refusal(lib, new_context(lib, 10000, 0), Scan("/t.ndjson", NDJSON, 0, False))
    assert_true(String(e).startswith("komira_json_binding answered bytes that are not a WireScanBinding: "), String(e))


def _frame_refusal(lib: Library, ctx: Int) -> KomiraError:
    try:
        _ = run_frame(lib, ctx, parquet_scan("/t.parquet"), List[Verb]())
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_frame_reads_its_source_then_runs_its_plan() raises:
    var lib = open_library(_MODES)
    var e = _frame_refusal(lib, new_context(lib, 10000, 0))
    assert_true(e.stage == Stage.BIND)
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_true(String(e).startswith("komira_parquet_source answered bytes that are not a WireParquetSource: "), String(e))
    e = _frame_refusal(lib, new_context(lib, 30000 + 4, 0))
    assert_equal(String(e), "stand-in refusal")
    assert_true(e.stage == Stage.PHYSICAL_PLAN)


def test_the_calls_of_a_files_source_answer_or_name_their_refusal() raises:
    var lib = open_library(_MODES)
    var ok = new_context(lib, 10000, 0)
    assert_equal(credential_add(lib, ok, 1, "lake"), 7)
    credential_set(lib, ok, 7, 1, "value")
    credential_seal(lib, ok, 7)
    bind_source(lib, ok, "#frame-source-1", List[UInt8](String("wire").as_bytes()))
    var no = new_context(lib, 100030, 0)
    var message = String("")
    try:
        _ = credential_add(lib, no, 1, "lake")
    except e:
        message = String(e)
    assert_equal(message, "komira_credential_add failed with status -3 and no message")
    try:
        credential_set(lib, no, 7, 1, "value")
    except e:
        message = String(e)
    assert_equal(message, "komira_credential_set failed with status -3 and no message")
    try:
        credential_seal(lib, no, 7)
    except e:
        message = String(e)
    assert_equal(message, "komira_credential_seal failed with status -3 and no message")
    try:
        bind_source(lib, no, "#frame-source-1", List[UInt8]())
    except e:
        message = String(e)
    assert_equal(message, "komira_bind_source failed with status -3 and no message")


def _bound_refusal(lib: Library, ctx: Int) -> KomiraError:
    try:
        _ = bound_source(lib, ctx, "#frame-source-1")
    except e:
        return e^
    return KomiraError(Stage.SETUP, "answered")


def test_a_bound_sources_bytes_are_read_by_the_two_call_protocol() raises:
    var lib = open_library(_MODES)
    assert_equal(String(from_utf8_lossy=Span(bound_source(lib, new_context(lib, 10000, 0), "#frame-source-1"))), "abc")
    assert_equal(len(bound_source(lib, new_context(lib, 30000, 0), "#frame-source-1")), 0)
    var e = _bound_refusal(lib, new_context(lib, 30, 0))
    assert_equal(String(e), "komira_bound_source failed with status -3 and no message")
    e = _bound_refusal(lib, new_context(lib, 40000, 0))
    assert_equal(String(e), "stand-in refusal")
    e = _bound_refusal(lib, new_context(lib, 20000, 0))
    assert_equal(String(e), "komira_bound_source changed its length between the two calls")
    assert_equal(e.code.value(), "RESULT_NOT_READ")
    assert_true(e.stage == Stage.BIND)


def test_a_files_frame_on_a_library_before_1_15_is_refused_before_anything_is_sealed() raises:
    var lib = open_library(_MODES)
    # Were a credential or a bind call made, this context would refuse it
    # with status -3; the refusal below is the ABI's.
    var e: KomiraError
    try:
        _ = run_frame(lib, new_context(lib, 110000, 0), files_scan(files("/data/t.parquet")), List[Verb]())
        e = KomiraError(Stage.RUNTIME, "answered")
    except err:
        e = err^
    assert_true(e.stage == Stage.SETUP)
    assert_equal(e.code.value(), "LIBRARY_VERSION_UNSUPPORTED")
    assert_true("komira_bound_source" in String(e), String(e))
    assert_true("ABI 1.15" in String(e), String(e))
    assert_true("ABI version 1.11" in String(e), String(e))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
