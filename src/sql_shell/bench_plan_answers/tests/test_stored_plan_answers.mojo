# The stored plans of the benchmark corpus, run by the stored-plan arm over the
# data they were made for, held to DuckDB's recorded answers.
#
# The plans, the TPC-H scale factor 1 files and DuckDB's answers to them, and
# the tiny h2o files with DuckDB's answers to them, are build outputs
# (//src/sql_shell:bench_plans, //src/tpch_answers:tpch_sf1). Each answer is
# compared as the benchmark runner compares it before it times anything: the
# order-independent signature of its rows against the recorded one with the
# float tolerance of `compare_signatures`, and the rows in the order of the
# query's ORDER BY keys the record holds.
#
# `stored_plan_gaps.tsv` lists the queries the arm does not answer, each with
# its refusal word for word (`<step>: <reason>`, as the arm keeps it): a query
# not listed that is refused or answered wrongly is a failure, a listed one that
# is answered is a failure (the line is to be removed), and a line naming no
# query of the corpus is a failure.
#
# What each test proves:
# - test_every_tpch_stored_plan_equals_duckdbs_answer: q1 to q22 of the corpus,
#   run from their stored plans over the staged scale factor 1 files, equal the
#   answers DuckDB recorded for them, or are the refusals the gap list holds.
# - test_every_h2o_stored_plan_equals_duckdbs_answer: the h2o group-by and
#   join queries, run from their stored plans over the tiny h2o files, equal
#   the answers DuckDB recorded over the same files, or are the refusals the
#   gap list holds.

from std.testing import TestSuite

from bench_corpus import Query, suite
from bench_duckdb import OrderKey, ReferenceSet, check_order, compare_signatures, parse_references, signature_of
from bench_plan_index import TableBinding, h2o_bindings, tpch_bindings
from bench_runner import ARM_ROWS, ArmAnswer, QuerySpec, StoredPlanArm
from runtime_paths import data_path, read_data

comptime _GAPS = "stored_plan_gaps.tsv"
comptime _THREADS = 4
comptime _MEMORY_BYTES = 8 * 1024 * 1024 * 1024


def _gaps() raises -> Dict[String, String]:
    var out = Dict[String, String]()
    for line in read_data(String(_GAPS)).split("\n"):
        var text = String(line)
        if text.byte_length() == 0 or text.startswith("#"):
            continue
        var tab = text.find("\t").or_else(-1)
        if tab < 0:
            raise Error(String(_GAPS) + ": a line has no tab: " + text)
        out[String(text[byte=0:tab])] = String(text[byte = tab + 1 : text.byte_length()])
    return out^


def _held(
    q: Query, reference: ReferenceSet, answer: ArmAnswer, refusal: String, gaps: Dict[String, String], mut problems: List[String]
) raises:
    var key = q.key()
    var gap = gaps.get(key)
    if answer.kind != ARM_ROWS:
        if not gap:
            problems.append(key + ": not answered: " + refusal)
        elif gap.value() != refusal:
            problems.append(key + ": refused as '" + refusal + "', the gap list holds '" + gap.value() + "'")
        return
    if gap:
        problems.append(key + ": answered, and listed as a gap")
        return
    var at = reference.find(key)
    if at < 0:
        problems.append(key + ": DuckDB recorded no answer for it")
        return
    ref want = reference.answers[at]
    var verdict = compare_signatures(signature_of(answer.rows), want.signature)
    if not verdict.identical:
        problems.append(key + ": differs from DuckDB: " + verdict.reasons[0])
        return
    if len(want.order) > 0:
        var order = check_order(answer.rows, want.order)
        if not order.ok:
            problems.append(key + ": " + order.label())


def _run_dataset(
    queries: List[Query],
    tables: List[TableBinding],
    reference: ReferenceSet,
    gaps: Dict[String, String],
    mut problems: List[String],
) raises:
    var arm = StoredPlanArm(data_path(String("plans")))
    arm.prepare(tables, _THREADS, _MEMORY_BYTES)
    for i in range(len(queries)):
        ref q = queries[i]
        var at = reference.find(q.key())
        var keys = List[OrderKey]()
        if at >= 0:
            keys = reference.answers[at].order.copy()
        var spec = QuerySpec(q.suite.copy(), q.id.copy(), q.dataset.copy(), q.text.copy(), keys^)
        var answer = arm.run(spec, True)
        _held(q, reference, answer, arm.last_refusal.copy(), gaps, problems)
    arm.close()


def _unnamed(gaps: Dict[String, String], known: List[String], mut problems: List[String]) raises:
    for item in gaps.items():
        var found = False
        for k in range(len(known)):
            if known[k] == item.key:
                found = True
        if not found:
            problems.append(String(_GAPS) + ": " + item.key + " names no query of the corpus")


def _fail_on(problems: List[String]) raises:
    if len(problems) > 0:
        var text = String("")
        for i in range(len(problems)):
            text += problems[i] + String("\n")
        raise Error(String(len(problems)) + " queries not held to DuckDB's answer:\n" + text)


def _keys_of(queries: List[Query]) -> List[String]:
    var out = List[String]()
    for i in range(len(queries)):
        out.append(queries[i].key())
    return out^


def test_every_tpch_stored_plan_equals_duckdbs_answer() raises:
    var reference = parse_references(read_data(String("tpch_answers.txt")))
    var queries = suite(String("tpch")).queries.copy()
    var gaps = _gaps()
    var problems = List[String]()
    _run_dataset(queries, tpch_bindings(data_path(String("tpch_data"))), reference, gaps, problems)
    _fail_on(problems)


def _of_dataset(queries: List[Query], dataset: String) -> List[Query]:
    var out = List[Query]()
    for i in range(len(queries)):
        if queries[i].dataset == dataset:
            out.append(queries[i].copy())
    return out^


def test_every_h2o_stored_plan_equals_duckdbs_answer() raises:
    var reference = parse_references(read_data(String("h2o_answers.txt")))
    var queries = suite(String("h2o")).queries.copy()
    var gaps = _gaps()
    var problems = List[String]()
    var data = data_path(String("h2o_data"))
    _run_dataset(_of_dataset(queries, String("h2o_groupby")), h2o_bindings(data, String("h2o_groupby")), reference, gaps, problems)
    _run_dataset(_of_dataset(queries, String("h2o_join")), h2o_bindings(data, String("h2o_join")), reference, gaps, problems)
    var known = _keys_of(suite(String("tpch")).queries)
    known.extend(_keys_of(queries))
    _unnamed(gaps, known, problems)
    _fail_on(problems)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
