# The identity corpora of the two MySQL kinds pass core's scan-identity
# audit (reproducible across two builds, no coarser in core's derived identity
# than in the kind's fingerprint, reaching the plan text), the corpora hold an
# entry for each input a fingerprint folds, and every entry validates against
# its descriptor.

from std.testing import TestSuite, assert_equal, assert_not_equal

from arrow.schema import Schema
from db_source_mysql import (
    mysql_query_binding,
    mysql_query_descriptor,
    mysql_query_identity_corpus,
    mysql_scan_identity_corpus,
    mysql_table_binding,
    mysql_table_descriptor,
    mysql_table_identity_corpus,
)
from plan_ir.scan_identity_render_audit import audit_scan_identity
from scan_source.scan_identity_audit import ScanIdentityCorpus
from scan_source.scan_kind_registry import ScanKindRegistry


def _registry() raises -> ScanKindRegistry:
    var reg = ScanKindRegistry()
    reg.register(mysql_table_descriptor())
    reg.register(mysql_query_descriptor())
    return reg^


def test_both_corpora_pass_the_core_audit() raises:
    var reg = _registry()
    var corpora = mysql_scan_identity_corpus()
    var rebuilt = mysql_scan_identity_corpus()
    assert_equal(len(corpora), 2)
    audit_scan_identity(reg, corpora, rebuilt)
    for c in range(len(corpora)):
        for i in range(corpora[c].num_entries()):
            reg.validate(corpora[c].bindings[i])


def test_each_kind_has_its_own_corpus_in_table_then_query_order() raises:
    var corpora = mysql_scan_identity_corpus()
    assert_equal(corpora[0].descriptor.kind_name, "komira.mysql.table")
    assert_equal(corpora[1].descriptor.kind_name, "komira.mysql.query")
    assert_equal(
        corpora[0].num_entries(), mysql_table_identity_corpus().num_entries()
    )
    assert_equal(
        corpora[1].num_entries(), mysql_query_identity_corpus().num_entries()
    )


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
    var table = mysql_table_identity_corpus()
    var table_labels: List[String] = [
        "baseline", "host", "port", "database", "table"
    ]
    assert_equal(table.num_entries(), len(table_labels))
    for i in range(len(table_labels)):
        assert_equal(table.labels[i], table_labels[i])
    _all_differ_from_baseline(table)
    var query = mysql_query_identity_corpus()
    var query_labels: List[String] = [
        "baseline", "host", "port", "database", "query"
    ]
    assert_equal(query.num_entries(), len(query_labels))
    for i in range(len(query_labels)):
        assert_equal(query.labels[i], query_labels[i])
    _all_differ_from_baseline(query)


def test_no_two_entries_of_a_corpus_share_a_fingerprint() raises:
    var table = mysql_table_identity_corpus()
    for i in range(table.num_entries()):
        for j in range(i + 1, table.num_entries()):
            assert_not_equal(
                table.bindings[i].fingerprint,
                table.bindings[j].fingerprint,
                table.labels[i] + " vs " + table.labels[j],
            )
    var query = mysql_query_identity_corpus()
    for i in range(query.num_entries()):
        for j in range(i + 1, query.num_entries()):
            assert_not_equal(
                query.bindings[i].fingerprint,
                query.bindings[j].fingerprint,
                query.labels[i] + " vs " + query.labels[j],
            )


def test_the_fingerprints_are_stable_across_two_builds() raises:
    var a = mysql_table_identity_corpus()
    var b = mysql_table_identity_corpus()
    for i in range(a.num_entries()):
        assert_equal(a.bindings[i].fingerprint, b.bindings[i].fingerprint)
        assert_equal(a.bindings[i].identity_hash(), b.bindings[i].identity_hash())


def test_the_credentials_name_moves_the_identity_and_not_the_fingerprint() raises:
    var a = mysql_table_binding(
        "db.example.com", 3306, "crm", "verify-full", "orders",
        "uri.aaaaaaaaaaaaaaaa", Schema(),
    )
    var b = mysql_table_binding(
        "db.example.com", 3306, "crm", "verify-full", "orders",
        "uri.bbbbbbbbbbbbbbbb", Schema(),
    )
    assert_equal(a.fingerprint, b.fingerprint)
    assert_not_equal(a.identity_hash(), b.identity_hash())
    var qa = mysql_query_binding(
        "db.example.com", 3306, "crm", "verify-full", "SELECT 1",
        "uri.aaaaaaaaaaaaaaaa", Schema(),
    )
    var qb = mysql_query_binding(
        "db.example.com", 3306, "crm", "verify-full", "SELECT 1",
        "uri.bbbbbbbbbbbbbbbb", Schema(),
    )
    assert_equal(qa.fingerprint, qb.fingerprint)
    assert_not_equal(qa.identity_hash(), qb.identity_hash())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
