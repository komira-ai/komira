# =============================================================================
# test_komira_protos.mojo -- the product protos of this repository.
# =============================================================================
#
# The `.proto` files of the proto packages under src/, as the build stages
# them at their import paths (each package's `[proto]` sub-target, or its
# `proto_srcs` target, at protos/<name>/; see BUCK), are indexed together.
# Nothing here lists the files: a file added to one of those packages is
# read the next time this test runs.
#
#   parsed       every file parses, and every staged directory holds one.
#   resolved     every type name resolves, but the well-known types
#                (`google.protobuf.*`), whose files are not among them; every
#                missing import is one of theirs.
#   cross-file   supervisor.proto's fields name broker.proto's messages,
#                which is an occurrence of broker's symbols in supervisor's
#                document.
# It prints the counts: files, definitions, resolved type names, unresolved
# type names and missing imports.
# =============================================================================

from std.os import listdir
from std.os.path import isdir
from std.testing import TestSuite, assert_true

from kg_scip import SCIP_ROLE_DEFINITION
from scip_proto import ProtoIndex, ProtoSource, index_proto_files

comptime _ROOT = "protos"


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _walk(dir: String, rel: String, mut out: List[ProtoSource]) raises:
    """Every `.proto` file under `dir`, at its path from the staged
    directory's root (its import path)."""
    var names = listdir(dir)
    for i in range(len(names)):
        var path = dir + "/" + names[i]
        var r = names[i] if rel.byte_length() == 0 else rel + "/" + names[i]
        if isdir(path):
            _walk(path, r, out)
        elif names[i].endswith(".proto"):
            out.append(ProtoSource(r, _read(path)))


def _sources() raises -> List[ProtoSource]:
    var out = List[ProtoSource]()
    var staged = listdir(String(_ROOT))
    assert_true(len(staged) > 0, "nothing is staged at " + String(_ROOT))
    for i in range(len(staged)):
        var before = len(out)
        _walk(String(_ROOT) + "/" + staged[i], "", out)
        assert_true(len(out) > before, "no .proto file is staged at " + String(_ROOT) + "/" + staged[i])
    return out^


def _index() raises -> ProtoIndex:
    return index_proto_files(_sources())


def test_every_type_resolves_but_the_well_known_types() raises:
    var idx = _index()
    var definitions = 0
    var resolved = 0
    for d in range(len(idx.documents)):
        ref doc = idx.documents[d]
        for i in range(len(doc.occurrences)):
            if doc.occurrences[i].symbol_roles == SCIP_ROLE_DEFINITION:
                definitions += 1
            else:
                resolved += 1
    for i in range(len(idx.unresolved)):
        ref u = idx.unresolved[i]
        assert_true(
            u.name.startswith("google.protobuf.") or u.name.startswith(".google.protobuf."),
            u.path + ": " + u.name + " does not resolve",
        )
    for i in range(len(idx.missing_imports)):
        ref m = idx.missing_imports[i]
        assert_true(m.import_path.startswith("google/protobuf/"), m.path + " imports " + m.import_path + ", not given")
    print(
        "komira protos:",
        len(idx.documents),
        "files,",
        definitions,
        "definitions,",
        resolved,
        "resolved type names,",
        len(idx.unresolved),
        "unresolved,",
        len(idx.missing_imports),
        "missing imports",
    )
    assert_true(definitions > 0 and resolved > 0)


def test_supervisor_names_broker_messages() raises:
    var idx = _index()
    var found = False
    for d in range(len(idx.documents)):
        ref doc = idx.documents[d]
        if doc.relative_path != "komira/supervisor/v1/supervisor.proto":
            continue
        for i in range(len(doc.occurrences)):
            if doc.occurrences[i].symbol_roles == 0 and doc.occurrences[i].symbol.startswith(
                "scip-proto . . . komira/broker/v1/"
            ):
                found = True
    assert_true(found, "supervisor.proto names no broker.proto message")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
