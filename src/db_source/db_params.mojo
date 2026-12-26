# =============================================================================
# db_params — the param keys of a database scan binding, and the argument
# codec.
# =============================================================================
#
# A database binding's params are a flat sorted map (`ScanParams`). Its
# location keys are `database`, `host`, `path`, `port`, `query`, `schema`,
# `table` and `tls`. A query read split on an integer column (polars'
# `partition_on`) adds `partition_column` and `partition_num`, and
# `partition_lo` and `partition_hi` when the range that places the cut points
# is given. The values of a parametrized
# query are `arg.0`, `arg.1`, ...: one key per value, the index in decimal with
# no leading zero, contiguous from 0. `ScanParams` sorts keys as text, so
# `arg.10` comes before `arg.2` in the map; `db_args_from_params` puts the
# values back in index order.
#
# A value that is bytes rides in a PARAM_BYTES param as lowercase hex, because
# a param's text is UTF-8 and raw bytes are not. `db_hex_encode` and
# `db_hex_decode` are that codec.
# =============================================================================

from scan_source.scan_params import ParamValue, ScanParams

from db_source.db_codes import DATABASE_LOCATION_REFUSED


comptime DB_PARAM_DATABASE: String = "database"
"""The database a server scan reads."""
comptime DB_PARAM_HOST: String = "host"
"""The host of the server a scan connects to."""
comptime DB_PARAM_PATH: String = "path"
"""The database file."""
comptime DB_PARAM_PORT: String = "port"
"""The TCP port of the server."""
comptime DB_PARAM_TABLE: String = "table"
"""The table a table scan reads."""
comptime DB_PARAM_TLS: String = "tls"
"""The transport security mode: `verify-full` or `require`."""
comptime DB_PARAM_QUERY: String = "query"
"""The one statement a query scan runs."""
comptime DB_PARAM_SCHEMA: String = "schema"
"""The schema a server table scan reads from."""
comptime DB_PARAM_ARG_PREFIX: String = "arg."
"""The prefix of a bound value's key; `db_arg_key` appends the index."""
comptime DB_PARAM_PARTITION_COLUMN: String = "partition_column"
"""The integer column a partitioned query read is split on."""
comptime DB_PARAM_PARTITION_HI: String = "partition_hi"
"""With `partition_lo`, the range whose cut points split the read; not a
bound."""
comptime DB_PARAM_PARTITION_LO: String = "partition_lo"
"""See `partition_hi`."""
comptime DB_PARAM_PARTITION_NUM: String = "partition_num"
"""How many ranges a partitioned read is split into."""

comptime _MAX_INDEX_DIGITS = 9


def db_arg_key(index: Int) -> String:
    """`arg.<index>`, the key of the `index`th bound value."""
    return String(DB_PARAM_ARG_PREFIX) + String(index)


def db_arg_index(key: String) raises -> Int:
    """The index of an `arg.<i>` key, or -1 when `key` is not an argument key
    (it does not start with `arg.`).

    Raises:
        DATABASE_LOCATION_REFUSED: the key starts with `arg.` and what follows
            is empty, longer than nine digits, has a leading zero, or is not
            a decimal number.
    """
    var prefix = String(DB_PARAM_ARG_PREFIX)
    if not key.startswith(prefix):
        return -1
    var bytes = key.as_bytes()
    var start = prefix.byte_length()
    var n = len(bytes)
    var head = String(DATABASE_LOCATION_REFUSED) + String(
        ": decode params: the key '"
    )
    if n == start:
        raise Error(head + key + String("' has no index after 'arg.'"))
    if n - start > _MAX_INDEX_DIGITS:
        raise Error(
            head + key + String("' has an index of more than 9 digits")
        )
    if bytes[start] == 48 and n - start > 1:
        raise Error(head + key + String("' has a leading zero in its index"))
    var value = 0
    for i in range(start, n):
        var c = Int(bytes[i])
        if c < 48 or c > 57:
            raise Error(
                head
                + key
                + String("' is not 'arg.' followed by a decimal number")
            )
        value = value * 10 + (c - 48)
    return value


def db_args_from_params(params: ScanParams) raises -> List[ParamValue]:
    """The bound values of `params`, in index order.

    Raises:
        DATABASE_LOCATION_REFUSED: an `arg.` key that `db_arg_index` refuses,
            or an index missing below the highest one present.
    """
    var count = 0
    for i in range(params.num_params()):
        if db_arg_index(params.key_at(i)) >= 0:
            count += 1
    var out = List[ParamValue]()
    for i in range(count):
        var v = params.get(db_arg_key(i))
        if not v:
            raise Error(
                String(DATABASE_LOCATION_REFUSED)
                + String(": decode params: the key '")
                + db_arg_key(i)
                + String("' is missing: argument keys run from 'arg.0'")
                + String(" without a gap")
            )
        out.append(v.value().copy())
    return out^


def _hex_digit(n: Int) -> String:
    if n < 10:
        return chr(Int(48 + n))
    return chr(Int(97 + (n - 10)))


def db_hex_encode(bytes: List[UInt8]) -> String:
    """The lowercase hex of `bytes`, two digits per byte."""
    var out = String("")
    for i in range(len(bytes)):
        var b = Int(bytes[i])
        out += _hex_digit(b // 16)
        out += _hex_digit(b % 16)
    return out^


def db_hex_decode(text: String) raises -> List[UInt8]:
    """The bytes of lowercase hex `text`. The empty text is no bytes.

    Raises:
        DATABASE_LOCATION_REFUSED: the length is odd, or a character is not a
            digit of `0123456789abcdef` (an uppercase digit is refused).
    """
    var chars = text.as_bytes()
    var n = len(chars)
    if n % 2 != 0:
        raise Error(
            String(DATABASE_LOCATION_REFUSED)
            + String(": decode bytes: the hex text has an odd length of ")
            + String(n)
        )
    var out = List[UInt8]()
    var i = 0
    while i < n:
        var hi = _hex_value(Int(chars[i]))
        var lo = _hex_value(Int(chars[i + 1]))
        if hi < 0 or lo < 0:
            var at = i if hi < 0 else i + 1
            raise Error(
                String(DATABASE_LOCATION_REFUSED)
                + String(": decode bytes: the character at position ")
                + String(at)
                + String(" is not a lowercase hex digit")
            )
        out.append(UInt8(hi * 16 + lo))
        i += 2
    return out^


def _hex_value(c: Int) -> Int:
    if c >= 48 and c <= 57:
        return c - 48
    if c >= 97 and c <= 102:
        return c - 87
    return -1
