# =============================================================================
# error_code -- the named code of an engine error, read from its reason
# =============================================================================
#
# An engine refusal names its code in its text: `LOWERING_WINDOW_UNSERVED: ...`.
# `error_code` reads that code back, so a caller that holds only the text (a
# reason from the SQL door, the plan door or a worker) names the code as
# libkomira does: `so`'s `Session` stores it as the context's last error code,
# which `komira_last_error_code` returns. It imports nothing.

def _is_upper(b: UInt8) -> Bool:
    return b >= 65 and b <= 90


def _is_upper_or_digit(b: UInt8) -> Bool:
    return _is_upper(b) or (b >= 48 and b <= 57)


def _upper_word_prefix(reason: String) -> String:
    """The leading token of `reason` that matches
    `[A-Z][A-Z0-9]*(_[A-Z0-9]+)+` and is followed by `: `; empty when the text
    does not start with one."""
    var bytes = reason.as_bytes()
    var n = len(bytes)
    if n == 0 or not _is_upper(bytes[0]):
        return String()
    var i = 1
    while i < n and _is_upper_or_digit(bytes[i]):
        i += 1
    var groups = 0
    while i + 1 < n and bytes[i] == 95 and _is_upper_or_digit(bytes[i + 1]):
        i += 2
        while i < n and _is_upper_or_digit(bytes[i]):
            i += 1
        groups += 1
    if groups == 0 or i + 1 >= n or bytes[i] != 58 or bytes[i + 1] != 32:
        return String()
    return String(reason[byte=0:i])


def error_code(reason: String) -> String:
    """The named code of an error whose reason is `reason`; empty when it has
    none.

    The three messages the file-source readers (`read_csv`, `read_json`,
    `read_orc` bindings) raise map to `SQL_SYNTAX_ERROR` (`SQL syntax error:
    `), `SQL_BIND_ERROR` (`SQL bind error: `) and `SQL_NOT_SUPPORTED` (`SQL not
    supported: `). Any other reason that starts with an upper-case
    word of two or more underscore-joined parts followed by `: `
    (`LOWERING_WINDOW_UNSERVED: ...`) has that word as its code. Anything else
    (`[Processor] ...`, `ERR: x`, a text with no prefix) has no code, with
    one exception: a sink's memory refusal, which the worker runtime wraps as
    `[Processor] MEMORY_BUDGET_EXCEEDED: ...`, has the code
    `MEMORY_BUDGET_EXCEEDED`.
    """
    var wrapped = "[Processor] MEMORY_BUDGET_EXCEEDED: "
    if reason.startswith(wrapped):
        return String("MEMORY_BUDGET_EXCEEDED")
    if reason.startswith("SQL syntax error: "):
        return String("SQL_SYNTAX_ERROR")
    if reason.startswith("SQL bind error: "):
        return String("SQL_BIND_ERROR")
    if reason.startswith("SQL not supported: "):
        return String("SQL_NOT_SUPPORTED")
    return _upper_word_prefix(reason)
