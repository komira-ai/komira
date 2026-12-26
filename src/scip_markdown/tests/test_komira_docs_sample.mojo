# =============================================================================
# test_komira_docs_sample.mojo -- the indexer over real komira documents.
# =============================================================================
#
# The BUCK file stages a sample of komira's packages, each one's doc_tree (all
# of its files at their paths in the repository) at tree/<name>/: libraries
# (README.md and sources) and packages of documentation only. Nothing here
# lists them: the test reads what was staged. The Mojo sources of a package
# (outside any tests/ directory) are indexed with scip_mojo into one
# MentionTable; each package's README.md is indexed as if its front matter
# were `governs: [<package>]`, every other document as it is.
#
#   every_document_is_well_formed  every staged document indexes; its SCIP
#       document encodes and decodes to the same bytes; each heading's
#       definition range is its text on its line; its anchors are unique;
#       every fenced code block is closed and its language is the first
#       word of its info string.
#   every_relative_anchor_link_resolves  every link with a `#anchor` to a
#       staged document (or to its own) names an anchor that document's
#       headings define: the reading of the repository's Markdown link
#       check, which holds these documents' links.
#   mentions_stay_in_their_package  every mention a README makes by name
#       is a symbol of the package it governs, every qualified one a symbol
#       of the package it names, and the name's last part is the symbol's
#       name; the READMEs make at least 50 mentions by the governs rule.
# =============================================================================

from std.collections import Dict
from std.os import listdir
from std.os.path import isdir
from std.testing import TestSuite, assert_equal, assert_true

from kg_scip import ScipDocument, parse_symbol_id
from scip_markdown import MENTION_GOVERNS, MENTION_QUALIFIED, MarkdownIndex, MentionTable, index_markdown
from scip_mojo import index_mojo_source


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _walk(dir: String, rel: String, mut out: List[String]) raises:
    """The files under `dir`, as paths relative to it, recursively."""
    var here = dir if rel.byte_length() == 0 else dir + "/" + rel
    var names = listdir(here)
    for i in range(len(names)):
        var r = names[i] if rel.byte_length() == 0 else rel + "/" + names[i]
        if isdir(dir + "/" + r):
            _walk(dir, r, out)
        else:
            out.append(r)


struct _Sample(Movable):
    """The staged files: each document's path in the repository to its
    staged path, the package each staged package README governs, and the
    table of every staged package's symbols."""

    var docs: Dict[String, String]
    var readme_of: Dict[String, String]
    var table: MentionTable

    def __init__(out self) raises:
        self.docs = Dict[String, String]()
        self.readme_of = Dict[String, String]()
        self.table = MentionTable()
        var staged = listdir(String("tree"))
        assert_true(len(staged) >= 10, "fewer than 10 packages are staged")
        var mojo_files = 0
        for s in range(len(staged)):
            var root = "tree/" + staged[s]
            var files = List[String]()
            _walk(root, "", files)
            for f in range(len(files)):
                ref path = files[f]
                if path.endswith(".md"):
                    self.docs[path] = root + "/" + path
                    if path == "src/" + staged[s] + "/README.md":
                        self.readme_of[path] = staged[s]
                if not path.endswith(".mojo") or path.find("/tests/").or_else(-1) >= 0 or not path.startswith("src/" + staged[s] + "/"):
                    continue
                var module = String(path[byte = 4 : path.byte_length() - 5]).replace("/", ".")
                if module.endswith(".__init__"):
                    var package = String(module[byte = 0 : module.byte_length() - 9])
                    module = package^
                var doc = index_mojo_source(path, module, _read(root + "/" + path)).document.copy()
                for i in range(len(doc.symbols)):
                    self.table.add(doc.symbols[i].symbol)
                mojo_files += 1
        assert_true(mojo_files >= 100, "fewer than 100 Mojo sources are staged: " + String(mojo_files))

    def index(self, path: String) raises -> MarkdownIndex:
        var text = _read(self.docs[path])
        if path in self.readme_of:
            text = "---\ngoverns: [" + self.readme_of[path] + "]\n---\n" + text.copy()
        return index_markdown(path, text, self.table)


def test_every_document_is_well_formed() raises:
    var sample = _Sample()
    var blocks = 0
    var headings = 0
    for e in sample.docs.items():
        var ix = sample.index(e.key)
        var lines = (
            ("---\ngoverns: [x]\n---\n" if e.key in sample.readme_of else String("")) + _read(e.value)
        ).split("\n")
        var bytes = ix.document.encode()
        assert_equal(ScipDocument.decode(Span(bytes)).encode(), bytes, e.key)
        var anchors = Dict[String, Int]()
        for h in range(len(ix.headings)):
            ref head = ix.headings[h]
            assert_true(head.anchor not in anchors, e.key + ": anchor `" + head.anchor + "` twice")
            anchors[head.anchor] = 1
            var line = String(lines[Int(head.range[0])]).replace("\r", "")
            assert_equal(String(line[byte = Int(head.range[1]) : Int(head.range[2])]), head.text, e.key)
            headings += 1
        for b in range(len(ix.code_blocks)):
            ref cb = ix.code_blocks[b]
            var where = e.key + ":" + String(cb.range[0] + 1)
            assert_true(cb.closed, where + ": a fenced block nothing closes")
            assert_true(cb.info.startswith(cb.language), where)
            assert_true(cb.language.find(" ").or_else(-1) < 0, where)
            blocks += 1
    assert_true(headings >= 100, "fewer than 100 headings: " + String(headings))
    assert_true(blocks >= 20, "fewer than 20 fenced blocks: " + String(blocks))


def _dirname(path: String) -> String:
    var at = path.rfind("/").or_else(-1)
    return String(path[byte=0:at]) if at >= 0 else String("")


def _normalize(path: String) -> String:
    """`path` with `.` and `dir/..` steps removed; empty when it leaves the
    root."""
    var out = List[String]()
    var parts = path.split("/")
    for i in range(len(parts)):
        var p = String(parts[i])
        if p == "" or p == ".":
            continue
        if p == "..":
            if len(out) == 0:
                return String("")
            _ = out.pop()
            continue
        out.append(p)
    return String("/").join(out)


def test_every_relative_anchor_link_resolves() raises:
    var sample = _Sample()
    var anchors = Dict[String, Dict[String, Int]]()
    var indexes = Dict[String, MarkdownIndex]()
    for e in sample.docs.items():
        var ix = sample.index(e.key)
        var mine = Dict[String, Int]()
        for h in range(len(ix.headings)):
            mine[ix.headings[h].anchor] = 1
        anchors[e.key] = mine^
        indexes[e.key] = ix^
    var checked = 0
    for e in indexes.items():
        ref links = e.value.links
        for k in range(len(links)):
            var t = links[k].target
            var hash = t.find("#").or_else(-1)
            if hash < 0 or t.find("://").or_else(-1) >= 0 or t.startswith("mailto:"):
                continue
            var file = String(t[byte=0:hash])
            var anchor = String(t[byte = hash + 1 : t.byte_length()])
            var target = e.key
            if file.byte_length() > 0:
                var dir = _dirname(e.key)
                target = _normalize(dir + "/" + file if dir.byte_length() > 0 else file)
            if target not in anchors:
                continue
            assert_true(anchor in anchors[target], e.key + ": `" + t + "` names no heading of " + target)
            checked += 1
    assert_true(checked >= 10, "fewer than 10 anchor links were checked: " + String(checked))


def _package(symbol: String) raises -> String:
    return parse_symbol_id(symbol).descriptors[0].name


def _last_name(symbol: String) raises -> String:
    var d = parse_symbol_id(symbol).descriptors.copy()
    return d[len(d) - 1].name


def test_mentions_stay_in_their_package() raises:
    var sample = _Sample()
    var by_governs = 0
    for e in sample.readme_of.items():
        var ix = sample.index(e.key)
        assert_equal(ix.scope, [e.value])
        for m in range(len(ix.mentions)):
            var name = ix.mentions[m].name
            var symbol = ix.mentions[m].symbol
            var rule = ix.mentions[m].rule
            var where = e.key + ": `" + name + "` matched " + symbol
            var parts = name.split(".")
            var first = String(parts[0])
            var last = String(parts[len(parts) - 1])
            assert_equal(_last_name(symbol), last, where)
            if rule == MENTION_GOVERNS:
                assert_equal(_package(symbol), e.value, where)
                by_governs += 1
            else:
                assert_equal(rule, MENTION_QUALIFIED, where)
                assert_equal(_package(symbol), first, where)
    assert_true(by_governs >= 50, "fewer than 50 mentions by the governs rule: " + String(by_governs))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
