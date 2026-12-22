# The identity corpora of the two SQLite kinds pass core's scan-identity audit
# (reproducible across two builds, no coarser in core's derived identity than
# in the kind's fingerprint, reaching the plan text), the corpora hold an entry
# for each input a fingerprint folds (the query kind's partition params
# among them), and every entry validates against its descriptor.

from std.testing import TestSuite, assert_equal, assert_not_equal, assert_true

from db_source_sqlite import (
    sqlite_query_descriptor,
    sqlite_query_identity_corpus,
    sqlite_scan_identity_corpus,
    sqlite_table_descriptor,
    sqlite_table_identity_corpus,
)
from plan_ir.scan_identity_render_audit import audit_scan_identity
from scan_source.scan_identity_audit import ScanIdentityCorpus
from scan_source.scan_kind_registry import ScanKindRegistry


def _registry() raises -> ScanKindRegistry:
    var reg = ScanKindRegistry()
    reg.register(sqlite_table_descriptor())
    reg.register(sqlite_query_descriptor())
    return reg^


def test_both_corpora_pass_the_core_audit() raises:
    var reg = _registry()
    var corpora = sqlite_scan_identity_corpus()
    var rebuilt = sqlite_scan_identity_corpus()
    assert_equal(len(corpora), 2)
    audit_scan_identity(reg, corpora, rebuilt)
    for c in range(len(corpora)):
        for i in range(corpora[c].num_entries()):
            reg.validate(corpora[c].bindings[i])


def test_each_kind_has_its_own_corpus_in_table_then_query_order() raises:
    var corpora = sqlite_scan_identity_corpus()
    assert_equal(corpora[0].descriptor.kind_name, "komira.sqlite.table")
    assert_equal(corpora[1].descriptor.kind_name, "komira.sqlite.query")
    assert_equal(corpora[0].num_entries(), sqlite_table_identity_corpus().num_entries())
    assert_equal(corpora[1].num_entries(), sqlite_query_identity_corpus().num_entries())


def _all_differ_from_baseline(corpus: ScanIdentityCorpus) raises:
    for i in range(1, corpus.num_entries()):
        assert_not_equal(
            corpus.bindings[0].fingerprint,
            corpus.bindings[i].fingerprint,
            corpus.labels[i],
        )
        assert_not_equal(
            corpus.bindings[0].identity_hash(),
            corpus.bindings[i].identity_hash(),
            corpus.labels[i],
        )


def test_every_varied_input_changes_the_fingerprint_and_core_identity() raises:
    var table = sqlite_table_identity_corpus()
    assert_equal(table.labels[0], "baseline")
    assert_equal(table.labels[1], "path")
    assert_equal(table.labels[2], "table")
    _all_differ_from_baseline(table)
    var query = sqlite_query_identity_corpus()
    assert_equal(query.labels[0], "baseline")
    # The partition params are each an input of the fingerprint.
    var partition_labels: List[String] = [
        "partition",
        "partition column",
        "partition num",
        "partition range",
        "partition range hi",
    ]
    for want in partition_labels:
        var found = False
        for i in range(query.num_entries()):
            if query.labels[i] == want:
                found = True
        assert_true(found, want)
    _all_differ_from_baseline(query)


def test_no_two_entries_of_a_corpus_share_a_fingerprint() raises:
    var query = sqlite_query_identity_corpus()
    for i in range(query.num_entries()):
        for j in range(i + 1, query.num_entries()):
            assert_not_equal(
                query.bindings[i].fingerprint,
                query.bindings[j].fingerprint,
                query.labels[i] + " vs " + query.labels[j],
            )


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
