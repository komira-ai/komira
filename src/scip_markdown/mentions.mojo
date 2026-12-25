# =============================================================================
# mentions -- which code symbols a document's code spans name.
# =============================================================================
#
# A code span is a mention when its text is a dotted name: identifiers
# (ASCII letters, digits and `_`, not starting with a digit) joined by `.`,
# then nothing, or a `(` or `[` and anything after it (`f(x) -> Int`). Any
# other span is no mention.
#
# A symbol of the table has a package, the name of its first descriptor (a
# namespace), and a path, the names of the descriptors after it. A mention is
# matched in two steps, and the first that applies decides:
#
#   1. Qualified. The mention has two or more parts and its first part is a
#      package of the table: it matches every symbol of that package whose
#      path ends with the other parts (`kg_scip.ScipDocument` matches
#      `kg_scip/document/ScipDocument#`). When none does, the mention is
#      unresolved; no simple-name match is tried.
#   2. Governs scope. Otherwise it matches every symbol of a package the
#      document governs whose path ends with all of its parts. A document that
#      governs no package matches nothing here, so a simple name never
#      matches a symbol of a package the document does not govern.
#
# A mention that matches nothing is unresolved, except a one-part name that
# is the name of a package of the table: it names that package, not a
# symbol, and is neither a mention nor unresolved. The matches of one mention
# are in the order the table received the symbols.
#
# A `governs:` entry names a package as a Buck label (`//src/kg_scip:kg_scip`
# or `cell//src/kg_scip:kg_scip`, the cell an identifier: the target's name;
# `//src/kg_scip`: the last part of the path) or as a bare package name
# (`kg_scip`). Any other entry, a file path or a URL for one, scopes no
# package.
# =============================================================================

from std.collections import Dict

from kg_scip import SCIP_SUFFIX_NAMESPACE, SCIP_SUFFIX_PARAMETER, SCIP_SUFFIX_TYPE_PARAMETER, parse_symbol_id

comptime _DOT: UInt8 = 0x2E


def _is_ident_start(c: UInt8) -> Bool:
    return (c >= UInt8(ord("a")) and c <= UInt8(ord("z"))) or (c >= UInt8(ord("A")) and c <= UInt8(ord("Z"))) or c == UInt8(ord("_"))


def _is_ident_byte(c: UInt8) -> Bool:
    return _is_ident_start(c) or (c >= UInt8(ord("0")) and c <= UInt8(ord("9")))


def _is_identifier(s: String) -> Bool:
    var b = s.as_bytes()
    if len(b) == 0 or not _is_ident_start(b[0]):
        return False
    for i in range(1, len(b)):
        if not _is_ident_byte(b[i]):
            return False
    return True


def mention_parts(text: String) -> List[String]:
    """The parts of the dotted name a code span's `text` is; none when it is
    not one."""
    var b = text.as_bytes()
    var parts = List[String]()
    var i = 0
    while True:
        if i >= len(b) or not _is_ident_start(b[i]):
            return List[String]()
        var s = i
        while i < len(b) and _is_ident_byte(b[i]):
            i += 1
        parts.append(String(text[byte=s:i]))
        if i < len(b) and b[i] == _DOT:
            i += 1
            continue
        break
    if i < len(b) and b[i] != UInt8(ord("(")) and b[i] != UInt8(ord("[")):
        return List[String]()
    return parts^


def governed_package(entry: String) -> String:
    """The package a `governs:` entry names, or empty when it names none."""
    var at = entry.find("//").or_else(-1)
    if at >= 0 and (at == 0 or _is_identifier(String(entry[byte=0:at]))):
        var label = String(entry[byte = at + 2 : entry.byte_length()])
        var colon = label.find(":").or_else(-1)
        var name = String(label[byte = colon + 1 : label.byte_length()]) if colon >= 0 else String(
            label[byte = label.rfind("/").or_else(-1) + 1 : label.byte_length()]
        )
        return name if _is_identifier(name) else String()
    return entry if _is_identifier(entry) else String()


@fieldwise_init
struct _Target(Copyable, Movable):
    var symbol: String
    var package: String
    var path: List[String]


struct MentionTable(Copyable, Movable):
    """The code symbols a document's mentions can match: global symbol ids
    with their package and path, indexed by the last name of the path.

    Build it with `add`, once per symbol id; `index_markdown` reads it.
    """

    var _targets: List[_Target]
    var _by_name: Dict[String, List[Int]]
    var _packages: Dict[String, Int]

    def __init__(out self):
        """An empty table: no mention matches anything."""
        self._targets = List[_Target]()
        self._by_name = Dict[String, List[Int]]()
        self._packages = Dict[String, Int]()

    def add(mut self, symbol: String) raises:
        """Adds the symbol id `symbol` (a SCIP symbol string). A local
        symbol, a parameter or type parameter, and an id already added are
        not added: a document cannot mention them, or mentions them once. A
        symbol whose only descriptor is its package's namespace adds the
        package and no symbol.

        Raises:
            An Error beginning `SCIP_SYMBOL_ID` when `symbol` does not parse,
            and one beginning `scip_markdown:` when it is global and its
            first descriptor is not a namespace, so it has no package.
        """
        var parsed = parse_symbol_id(symbol)
        if parsed.is_local():
            return
        ref d = parsed.descriptors
        if d[0].suffix != SCIP_SUFFIX_NAMESPACE:
            raise Error("scip_markdown: symbol `" + symbol + "` has no package: its first descriptor is not a namespace")
        self._packages[d[0].name] = 1
        var last = d[len(d) - 1].suffix
        if len(d) == 1 or last == SCIP_SUFFIX_PARAMETER or last == SCIP_SUFFIX_TYPE_PARAMETER:
            return
        var name = d[len(d) - 1].name
        if name in self._by_name:
            var ids = self._by_name[name].copy()
            for k in range(len(ids)):
                if self._targets[ids[k]].symbol == symbol:
                    return
            self._by_name[name].append(len(self._targets))
        else:
            self._by_name[name] = [len(self._targets)]
        var path = List[String]()
        for k in range(1, len(d)):
            path.append(d[k].name)
        self._targets.append(_Target(symbol, d[0].name, path^))

    def _is_package(self, name: String) -> Bool:
        """Whether a symbol of package `name` was added."""
        return name in self._packages

    def _matches(self, parts: List[String], packages: List[String]) raises -> List[String]:
        """The symbols of packages `packages` whose path ends with `parts`,
        in the order they were added."""
        var out = List[String]()
        var name = parts[len(parts) - 1]
        if name not in self._by_name:
            return out^
        ref ids = self._by_name[name]
        for k in range(len(ids)):
            ref t = self._targets[ids[k]]
            var in_scope = False
            for p in range(len(packages)):
                if packages[p] == t.package:
                    in_scope = True
            if not in_scope or len(t.path) < len(parts):
                continue
            var tail = True
            var off = len(t.path) - len(parts)
            for q in range(len(parts)):
                if t.path[off + q] != parts[q]:
                    tail = False
            if tail:
                out.append(t.symbol)
        return out^
