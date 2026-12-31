# What a stored plan and the runner agree on: where the plans are, how the
# index of a directory of plans reads, and the placeholder path a plan holds
# for each table.
#
# A directory of plans (`bench_plans`, the plan writer) holds
#
#   plans.tsv               the index: one line per query key, in byte order
#   <suite>/<id>.plan       the plan bytes of a query the SQL library planned
#
# A line of the index is `key TAB sha256 TAB tables` for a plan (the digest of
# the query text the plan was made from, and the tables it reads, comma-joined
# in byte order) and `key TAB sha256 TAB TAB text` for a query the SQL library
# refused (`text` is the refusal, `<step>: <reason>`, with a tab or a line end
# written as a space). The second form has an empty third column and a fourth.
#
# A plan is made once, but the files it reads are known only when the benchmark
# runs, so the plan holds each table at a placeholder path (`placeholder_path`):
# a fixed absolute path that names no file, longer than `PLACEHOLDER_MIN_BYTES`
# so a real path fits in it. `bind_plan_paths` writes the real path over each
# placeholder in the plan's bytes. The real path is padded to the placeholder's
# exact byte length with `/` characters put before its last component (several
# slashes in a row name the same file), so no length in the plan's protobuf
# changes. A path too long for its placeholder is refused by name.

from .tables import TableBinding

comptime PLAN_INDEX_FILE = "plans.tsv"
"""The index's file name inside a directory of plans."""

comptime PLAN_FILE_SUFFIX = ".plan"
"""The suffix of a plan's file: `<suite>/<id>.plan`."""

comptime PLACEHOLDER_MIN_BYTES: Int = 1024
"""A placeholder path is at least this many bytes, so a real path of up to that
length fits a stored plan."""

comptime _ROOT_HEAD = "/stored-plan-root"


def placeholder_root() -> String:
    """The directory every placeholder path sits in: `/stored-plan-root`
    followed by `/d` until the text holds `PLACEHOLDER_MIN_BYTES` bytes."""
    var root = String(_ROOT_HEAD)
    while root.byte_length() < PLACEHOLDER_MIN_BYTES:
        root += String("/d")
    return root^


def placeholder_path(table: String) -> String:
    """The path a plan holds for `table`: the root, then `<table>.parquet`.
    It names no file; its bytes are fixed for each table."""
    return placeholder_root() + String("/") + table + String(".parquet")


def plan_file_of(plans_dir: String, key: String) -> String:
    """The plan file of query `key` (`suite/id`) in `plans_dir`."""
    return plans_dir + String("/") + key + String(PLAN_FILE_SUFFIX)


struct PlanIndexEntry(Copyable, Movable):
    """One line of the index: the query's `key` and the `sha256` of its text,
    and either the `tables` its plan reads or, when the SQL library refused the
    query, the `refusal` text (`<step>: <reason>`)."""

    var key: String
    var sha256: String
    var tables: List[String]
    var refusal: Optional[String]

    def __init__(out self, var key: String, var sha256: String, var tables: List[String]):
        self.key = key^
        self.sha256 = sha256^
        self.tables = tables^
        self.refusal = None

    def __init__(out self, var key: String, var sha256: String, var refusal: String):
        self.key = key^
        self.sha256 = sha256^
        self.tables = List[String]()
        self.refusal = Optional[String](refusal^)


def _one_line(text: String) -> String:
    var out = List[UInt8]()
    for b in text.as_bytes():
        if b == 0x09 or b == 0x0A or b == 0x0D:
            out.append(0x20)
        else:
            out.append(b)
    return String(unsafe_from_utf8=Span(out))


def format_plan_index(entries: List[PlanIndexEntry]) -> String:
    """The index text of `entries`, one line each in the order given."""
    var out = String("")
    for i in range(len(entries)):
        ref e = entries[i]
        out += e.key + String("\t") + e.sha256 + String("\t")
        if e.refusal:
            out += String("\t") + _one_line(e.refusal.value())
        else:
            for t in range(len(e.tables)):
                if t > 0:
                    out += String(",")
                out += e.tables[t]
        out += String("\n")
    return out^


def parse_plan_index(text: String) raises -> List[PlanIndexEntry]:
    """The entries of an index text, in its order. Raises on a line that is not
    one of the two forms, a key repeated, or lines not in byte order of the key."""
    var out = List[PlanIndexEntry]()
    var lines = text.split("\n")
    for i in range(len(lines)):
        var line = String(lines[i])
        if line.byte_length() == 0:
            continue
        var cols = line.split("\t")
        var n = len(cols)
        if n != 3 and n != 4:
            raise Error("plan index line " + String(i + 1) + " has " + String(n) + " columns, not 3 or 4")
        var key = String(cols[0])
        var sha = String(cols[1])
        if len(out) > 0 and not (out[len(out) - 1].key < key):
            raise Error("plan index line " + String(i + 1) + ": " + key + " does not sort after " + out[len(out) - 1].key)
        if n == 4:
            if String(cols[2]).byte_length() != 0:
                raise Error("plan index line " + String(i + 1) + ": a refusal line has tables")
            out.append(PlanIndexEntry(key^, sha^, String(cols[3])))
        else:
            var tables = List[String]()
            var list = String(cols[2])
            if list.byte_length() == 0:
                raise Error("plan index line " + String(i + 1) + ": " + key + " reads no table")
            for t in list.split(","):
                tables.append(String(t))
            out.append(PlanIndexEntry(key^, sha^, tables^))
    return out^


def padded_path(real: String, length: Int, table: String) raises -> String:
    """`real` as a path of exactly `length` bytes naming the same file: slashes
    are added before its last component. Raises, naming `table`, when `real` is
    longer than that allows."""
    var slash = real.rfind("/").or_else(-1)
    var dir = String(".")
    var file = real.copy()
    if slash >= 0:
        dir = String(real[byte=0:slash])
        file = String(real[byte = slash + 1 : real.byte_length()])
    var base = dir.byte_length() + 1 + file.byte_length()
    if base > length:
        raise Error(
            "table " + table + " is at " + real + ", " + String(base)
            + " bytes as a path, and the plan holds " + String(length)
            + " bytes for it: the path is too long for the stored plan"
        )
    var out = dir.copy()
    for _ in range(1 + length - base):
        out += String("/")
    return out + file


def _find(hay: List[UInt8], needle: List[UInt8], from_at: Int) -> Int:
    var n = len(needle)
    var i = from_at
    while i + n <= len(hay):
        if hay[i] == needle[0]:
            var j = 1
            while j < n and hay[i + j] == needle[j]:
                j += 1
            if j == n:
                return i
        i += 1
    return -1


def holds_placeholder(plan: List[UInt8], table: String) -> Bool:
    """Whether `plan` holds the placeholder path of `table`."""
    var holder = List[UInt8]()
    for b in placeholder_path(table).as_bytes():
        holder.append(b)
    return _find(plan, holder, 0) >= 0


def bind_plan_paths(
    plan: List[UInt8], tables: List[String], bindings: List[TableBinding]
) raises -> List[UInt8]:
    """`plan` with every placeholder of each table of `tables` replaced by that
    table's real path in `bindings`, padded to the placeholder's length. Only
    the placeholder's exact bytes change, so the plan's lengths stay valid.

    Raises:
        Error naming the table when `bindings` has none of that name, when its
        path is too long for the placeholder, or when the plan holds none of
        its placeholder.
    """
    var out = plan.copy()
    for t in range(len(tables)):
        var name = tables[t].copy()
        var real = String("")
        var found_binding = False
        for b in range(len(bindings)):
            if bindings[b].name == name:
                real = bindings[b].path.copy()
                found_binding = True
        if not found_binding:
            raise Error("the stored plan reads table " + name + ", which the run does not register")
        var holder = placeholder_path(name)
        var holder_bytes = List[UInt8]()
        for b in holder.as_bytes():
            holder_bytes.append(b)
        var padded = padded_path(real, holder.byte_length(), name)
        var padded_bytes = padded.as_bytes()
        var at = _find(out, holder_bytes, 0)
        if at < 0:
            raise Error("the stored plan holds no placeholder path for table " + name)
        while at >= 0:
            for k in range(len(padded_bytes)):
                out[at + k] = padded_bytes[k]
            at = _find(out, holder_bytes, at + len(holder_bytes))
    return out^
