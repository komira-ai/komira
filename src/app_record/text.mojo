# =============================================================================
# app_record/text.mojo -- code points and the grammars of the record's strings.
# =============================================================================
#
# Lengths are counted in Unicode code points, as JSON Schema's `minLength` and
# `maxLength` count them. Every string here is well-formed UTF-8 (a Mojo
# `String`, or text the strict `json` parser accepted).
#
# The grammars are the schema's patterns, decided character by character:
#   * app `name` and `environment_id`: `^[a-z][a-z0-9]*(-[a-z0-9]+)*$`;
#   * kind and setting `name`: `^[a-z][a-z0-9]*(_[a-z0-9]+)*$`;
#   * a UUID: `^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`;
#   * a key coordinate: `^[A-Za-z0-9_-]{43}$`;
#   * `https_url`: `https://`, DNS labels of `a-z 0-9 -` (1 to 63, no `-` at
#     either end, the last starting with a letter), an optional port 1 to
#     65535 with no leading zero, an optional path from `/` and an optional
#     query from `?` of the pattern's character classes, at most 2048.
#
# The credential patterns of `looks_like_credential` are the registry's
# `secret_value_refused` patterns, matched anywhere in the string:
#   * PEM armour, the substring `-----BEGIN `;
#   * a JWT, `eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+`;
#   * a URL with userinfo, `[A-Za-z][A-Za-z0-9+.-]*://[^/?#\s@]+@`, where
#     `\s` is ECMA-262's white space and line terminators (the dialect of
#     JSON Schema's patterns).
# =============================================================================

comptime HTTPS_URL_MAX_LENGTH: Int = 2048


def code_points(s: String) -> List[Int]:
    """The code points of `s`, in order."""
    var out = List[Int]()
    var b = s.as_bytes()
    var i = 0
    var n = len(b)
    while i < n:
        var c0 = Int(b[i])
        if c0 < 0x80:
            out.append(c0)
            i += 1
        elif c0 < 0xE0:
            out.append(((c0 & 0x1F) << 6) | (Int(b[i + 1]) & 0x3F))
            i += 2
        elif c0 < 0xF0:
            out.append(
                ((c0 & 0x0F) << 12)
                | ((Int(b[i + 1]) & 0x3F) << 6)
                | (Int(b[i + 2]) & 0x3F)
            )
            i += 3
        else:
            out.append(
                ((c0 & 0x07) << 18)
                | ((Int(b[i + 1]) & 0x3F) << 12)
                | ((Int(b[i + 2]) & 0x3F) << 6)
                | (Int(b[i + 3]) & 0x3F)
            )
            i += 4
    return out^


def code_point_count(s: String) -> Int:
    """The number of code points of `s`: its bytes that do not continue a
    multibyte sequence."""
    var count = 0
    var b = s.as_bytes()
    for i in range(len(b)):
        if (Int(b[i]) & 0xC0) != 0x80:
            count += 1
    return count


def is_white_space(cp: Int) -> Bool:
    """True for a code point with the Unicode `White_Space` property."""
    return (
        (cp >= 0x09 and cp <= 0x0D)
        or cp == 0x20
        or cp == 0x85
        or cp == 0xA0
        or cp == 0x1680
        or (cp >= 0x2000 and cp <= 0x200A)
        or cp == 0x2028
        or cp == 0x2029
        or cp == 0x202F
        or cp == 0x205F
        or cp == 0x3000
    )


def is_control(cp: Int) -> Bool:
    """True for a code point of general category `Cc`."""
    return cp <= 0x1F or (cp >= 0x7F and cp <= 0x9F)


def _is_ecma_space(cp: Int) -> Bool:
    # ECMA-262 `\s`: WhiteSpace and LineTerminator.
    return (
        (cp >= 0x09 and cp <= 0x0D)
        or cp == 0x20
        or cp == 0xA0
        or cp == 0x1680
        or (cp >= 0x2000 and cp <= 0x200A)
        or cp == 0x2028
        or cp == 0x2029
        or cp == 0x202F
        or cp == 0x205F
        or cp == 0x3000
        or cp == 0xFEFF
    )


def _lower(c: Int) -> Bool:
    return c >= ord("a") and c <= ord("z")


def _upper(c: Int) -> Bool:
    return c >= ord("A") and c <= ord("Z")


def _digit(c: Int) -> Bool:
    return c >= ord("0") and c <= ord("9")


def _hex_lower(c: Int) -> Bool:
    return _digit(c) or (c >= ord("a") and c <= ord("f"))


def _b64url(c: Int) -> Bool:
    return _lower(c) or _upper(c) or _digit(c) or c == ord("_") or c == ord("-")


def _bytes(s: String) -> List[Int]:
    var out = List[Int]()
    var b = s.as_bytes()
    for i in range(len(b)):
        out.append(Int(b[i]))
    return out^


def is_joined_name(s: String, separator: Int) -> Bool:
    """True when `s` is `[a-z][a-z0-9]*(S[a-z0-9]+)*`, `S` the separator:
    lowercase ASCII letters and digits, single separators between them,
    starting with a letter."""
    var b = _bytes(s)
    if len(b) == 0 or not _lower(b[0]):
        return False
    for i in range(1, len(b)):
        if b[i] == separator:
            if i + 1 == len(b) or b[i + 1] == separator:
                return False
        elif not (_lower(b[i]) or _digit(b[i])):
            return False
    return True


def is_uuid(s: String) -> Bool:
    """True when `s` is a hyphenated lowercase UUID."""
    var b = _bytes(s)
    if len(b) != 36:
        return False
    for i in range(36):
        if i == 8 or i == 13 or i == 18 or i == 23:
            if b[i] != ord("-"):
                return False
        elif not _hex_lower(b[i]):
            return False
    return True


def is_key_coordinate(s: String) -> Bool:
    """True when `s` is 43 base64url characters."""
    var b = _bytes(s)
    if len(b) != 43:
        return False
    for i in range(43):
        if not _b64url(b[i]):
            return False
    return True


def _host_char(c: Int) -> Bool:
    return _lower(c) or _digit(c) or c == ord("-") or c == ord(".")


def _path_char(c: Int) -> Bool:
    # `[A-Za-z0-9._~!$&'()*+,;=:/%-]`
    if _lower(c) or _upper(c) or _digit(c):
        return True
    comptime others: StaticString = "._~!$&'()*+,;=:/%-"
    var o = others.as_bytes()
    for i in range(len(o)):
        if c == Int(o[i]):
            return True
    return False


def _valid_labels(b: List[Int], start: Int, end: Int) -> Bool:
    # The host `b[start:end]`, of host characters only: labels joined by `.`,
    # each 1 to 63, no `-` at either end, the last starting with a letter.
    if start == end:
        return False
    var label_start = start
    var i = start
    while i <= end:
        if i == end or b[i] == ord("."):
            var n = i - label_start
            if n < 1 or n > 63:
                return False
            if b[label_start] == ord("-") or b[i - 1] == ord("-"):
                return False
            if i == end and not _lower(b[label_start]):
                return False
            label_start = i + 1
        i += 1
    return True


def is_https_url(s: String) -> Bool:
    """True when `s` matches the record's `https_url` grammar (see the file
    header), at most `HTTPS_URL_MAX_LENGTH` long."""
    if code_point_count(s) > HTTPS_URL_MAX_LENGTH:
        return False
    var b = _bytes(s)
    comptime scheme: StaticString = "https://"
    var sb = scheme.as_bytes()
    if len(b) < len(sb):
        return False
    for i in range(len(sb)):
        if b[i] != Int(sb[i]):
            return False
    var p = len(sb)
    var host_start = p
    while p < len(b) and _host_char(b[p]):
        p += 1
    if not _valid_labels(b, host_start, p):
        return False
    if p < len(b) and b[p] == ord(":"):
        p += 1
        var port_start = p
        var port = 0
        while p < len(b) and _digit(b[p]):
            if p - port_start == 5:
                return False
            port = port * 10 + (b[p] - ord("0"))
            p += 1
        if p == port_start or b[port_start] == ord("0") or port > 65535:
            return False
    if p < len(b) and b[p] == ord("/"):
        while p < len(b) and _path_char(b[p]):
            p += 1
    if p < len(b) and b[p] == ord("?"):
        p += 1
        while p < len(b) and (_path_char(b[p]) or b[p] == ord("?")):
            p += 1
    return p == len(b)


def _has_pem(cps: List[Int]) -> Bool:
    comptime armour: StaticString = "-----BEGIN "
    var a = armour.as_bytes()
    var n = len(a)
    for i in range(len(cps) - n + 1):
        var hit = True
        for j in range(n):
            if cps[i + j] != Int(a[j]):
                hit = False
                break
        if hit:
            return True
    return False


def _run_ends(cps: List[Int], userinfo: Bool) -> List[Int]:
    # For each position k, the end of the run from k of base64url characters
    # (`userinfo` false) or of userinfo characters, `[^/?#\s@]` (true): one
    # pass from the right, so each pattern below is linear in the string.
    var ends = List[Int](length=len(cps) + 1, fill=len(cps))
    var k = len(cps) - 1
    while k >= 0:
        var c = cps[k]
        var inside: Bool
        if userinfo:
            inside = not (
                c == ord("/") or c == ord("?") or c == ord("#") or c == ord("@") or _is_ecma_space(c)
            )
        else:
            inside = _b64url(c)
        ends[k] = ends[k + 1] if inside else k
        k -= 1
    return ends^


def _has_jwt(cps: List[Int]) -> Bool:
    # `[A-Za-z0-9_-]+` excludes `.`, so each run ends at the first character
    # outside it, which must be the `.`.
    var ends = _run_ends(cps, False)
    for i in range(len(cps) - 2):
        if cps[i] != ord("e") or cps[i + 1] != ord("y") or cps[i + 2] != ord("J"):
            continue
        var p = ends[i + 3]
        if p == i + 3 or p >= len(cps) or cps[p] != ord("."):
            continue
        var q = ends[p + 1]
        if q == p + 1 or q >= len(cps) or cps[q] != ord("."):
            continue
        if ends[q + 1] > q + 1:
            return True
    return False


def _scheme_char(c: Int) -> Bool:
    return _lower(c) or _upper(c) or _digit(c) or c == ord("+") or c == ord(".") or c == ord("-")


def _has_userinfo_url(cps: List[Int]) -> Bool:
    var ends = _run_ends(cps, True)
    # Whether some letter lies in the run of scheme characters ending at k.
    var letter_in_run = False
    for i in range(len(cps)):
        var c = cps[i]
        if not _scheme_char(c):
            if (
                c == ord(":")
                and letter_in_run
                and i + 2 < len(cps)
                and cps[i + 1] == ord("/")
                and cps[i + 2] == ord("/")
            ):
                # A scheme ends right before `://`; a letter in the run
                # before it can start one. Then `[^/?#\s@]+@`.
                var p = ends[i + 3]
                if p > i + 3 and p < len(cps) and cps[p] == ord("@"):
                    return True
            letter_in_run = False
        elif _lower(c) or _upper(c):
            letter_in_run = True
    return False


def looks_like_credential(s: String) -> Bool:
    """True when `s` holds PEM armour, a JWT-shaped substring or a URL with
    userinfo (see the file header)."""
    var cps = code_points(s)
    return _has_pem(cps) or _has_jwt(cps) or _has_userinfo_url(cps)
