# =============================================================================
# canonical -- one order for a document's occurrences and symbols.
# =============================================================================
#
# An indexer may list a file's occurrences and symbols in any order, so the
# same index could have many encodings. `canonicalize_document` sorts them, so
# the stored bytes depend only on what the index says:
#
#   occurrences    by range (element by element, a shorter range first when
#                  one is a prefix of the other), then symbol id (bytes), then
#                  symbol roles, then enclosing range, then the occurrence's
#                  own encoding;
#   symbols        by symbol id (bytes), then the symbol's own encoding, after
#                  each symbol's relationships are sorted by symbol id (bytes),
#                  then the relationship's own encoding.
#
# The last key, the element's encoding, makes the order total: two elements
# that tie on it are the same bytes, so which comes first changes nothing.
# Duplicates are kept. Nothing else moves: documentation strings keep their
# order, and kept unknown fields stay as they are.
#
# Each element gets one sort key, a byte string whose byte order is the order
# above, and one stable merge sort orders them. In a key an int32 is four
# big-endian bytes with the sign bit flipped (so -1 sorts before 0), a list of
# them is each behind a 0x01 and ends in 0x00, and a string's bytes have each
# 0x00 written 0x00 0xFF and end in 0x00 0x00; so no part of a key is a prefix
# of a different part, and comparing keys compares the parts in turn.

from kg_scip import ScipDocument, ScipOccurrence, ScipRelationship, ScipSymbolInformation


def _put_int32(mut k: List[UInt8], v: Int32):
    var u = (Int(v) + 0x80000000) & 0xFFFFFFFF
    k.append(UInt8((u >> 24) & 0xFF))
    k.append(UInt8((u >> 16) & 0xFF))
    k.append(UInt8((u >> 8) & 0xFF))
    k.append(UInt8(u & 0xFF))


def _put_int32s(mut k: List[UInt8], vs: List[Int32]):
    for i in range(len(vs)):
        k.append(1)
        _put_int32(k, vs[i])
    k.append(0)


def _put_text(mut k: List[UInt8], s: String):
    var b = s.as_bytes()
    for i in range(len(b)):
        k.append(b[i])
        if b[i] == 0:
            k.append(0xFF)
    k.append(0)
    k.append(0)


def _put_raw(mut k: List[UInt8], raw: List[UInt8]):
    for i in range(len(raw)):
        k.append(raw[i])


def _less(a: List[UInt8], b: List[UInt8]) -> Bool:
    """Whether `a` sorts before `b`, byte by byte."""
    var n = min(len(a), len(b))
    for i in range(n):
        if a[i] != b[i]:
            return a[i] < b[i]
    return len(a) < len(b)


def sorted_order(keys: List[List[UInt8]]) -> List[Int]:
    """The positions of `keys` in ascending byte order (a stable merge sort)."""
    var n = len(keys)
    var order = List[Int](capacity=n)
    for i in range(n):
        order.append(i)
    var tmp = List[Int](length=n, fill=0)
    var width = 1
    while width < n:
        var lo = 0
        while lo < n:
            var mid = min(lo + width, n)
            var hi = min(lo + 2 * width, n)
            var i = lo
            var j = mid
            var k = lo
            while i < mid and j < hi:
                if _less(keys[order[j]], keys[order[i]]):
                    tmp[k] = order[j]
                    j += 1
                else:
                    tmp[k] = order[i]
                    i += 1
                k += 1
            while i < mid:
                tmp[k] = order[i]
                i += 1
                k += 1
            while j < hi:
                tmp[k] = order[j]
                j += 1
                k += 1
            lo = hi
        for x in range(n):
            order[x] = tmp[x]
        width *= 2
    return order^


def _occurrence_key(o: ScipOccurrence) -> List[UInt8]:
    var k = List[UInt8]()
    _put_int32s(k, o.range)
    _put_text(k, o.symbol)
    _put_int32(k, o.symbol_roles)
    _put_int32s(k, o.enclosing_range)
    _put_raw(k, o.encode())
    return k^


def _relationship_key(r: ScipRelationship) -> List[UInt8]:
    var k = List[UInt8]()
    _put_text(k, r.symbol)
    _put_raw(k, r.encode())
    return k^


def _symbol_key(s: ScipSymbolInformation) -> List[UInt8]:
    var k = List[UInt8]()
    _put_text(k, s.symbol)
    _put_raw(k, s.encode())
    return k^


def canonicalize_document(document: ScipDocument) -> ScipDocument:
    """`document` with its occurrences, symbols and each symbol's
    relationships in the canonical order (see the module header)."""
    var out = document.copy()

    var okeys = List[List[UInt8]](capacity=len(document.occurrences))
    for i in range(len(document.occurrences)):
        okeys.append(_occurrence_key(document.occurrences[i]))
    var oorder = sorted_order(okeys)
    for i in range(len(oorder)):
        out.occurrences[i] = document.occurrences[oorder[i]].copy()

    var symbols = List[ScipSymbolInformation](capacity=len(document.symbols))
    for i in range(len(document.symbols)):
        var s = document.symbols[i].copy()
        var rkeys = List[List[UInt8]](capacity=len(s.relationships))
        for j in range(len(s.relationships)):
            rkeys.append(_relationship_key(s.relationships[j]))
        var rorder = sorted_order(rkeys)
        for j in range(len(rorder)):
            s.relationships[j] = document.symbols[i].relationships[rorder[j]].copy()
        symbols.append(s^)
    var skeys = List[List[UInt8]](capacity=len(symbols))
    for i in range(len(symbols)):
        skeys.append(_symbol_key(symbols[i]))
    var sorder = sorted_order(skeys)
    for i in range(len(sorder)):
        out.symbols[i] = symbols[sorder[i]].copy()
    return out^
