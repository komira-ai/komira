# =============================================================================
# sql_shell/refusal.mojo -- ShellRefusal: the step that refused, and its text
# =============================================================================
#
# What every refusal of the SQL shell carries: the step that refused and the
# whole message, in the form libkomira's SQL call leaves as its last error
# today, `<step>: <reason>`, with ` at line <L>, column <C>` after the reason
# of a parse refusal. The steps keep today's names: `parse` and `bind` are the
# shell's own (the SQL library runs them in this process), and `optimize`,
# `lower` and `execute` come back from libkomira's plan door with its message
# unchanged. Nothing here imports the plan door: a refusal is a plain value.

from sql.sql_position import SqlPosition

comptime STEP_PARSE = "parse"
"""The SQL text did not tokenize or parse."""
comptime STEP_BIND = "bind"
"""The parsed statement did not bind against the catalog, is a statement the
plan door cannot run, or its plan has no form on the wire."""
comptime STEP_OPTIMIZE = "optimize"
comptime STEP_LOWER = "lower"
comptime STEP_EXECUTE = "execute"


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
    """The named code of a refusal whose reason (its text after `<step>: `)
    is `reason`; empty when it has none. The rule is libkomira's for its last
    error's code (`komira_last_error_code`): `SQL syntax error: ` is
    `SQL_SYNTAX_ERROR`, `SQL bind error: ` `SQL_BIND_ERROR`, `SQL not
    supported: ` `SQL_NOT_SUPPORTED`, `[Processor] MEMORY_BUDGET_EXCEEDED: `
    `MEMORY_BUDGET_EXCEEDED`; any other reason that starts with an upper-case
    word of two or more underscore-joined parts followed by `: ` has that word
    as its code."""
    if reason.startswith("[Processor] MEMORY_BUDGET_EXCEEDED: "):
        return String("MEMORY_BUDGET_EXCEEDED")
    if reason.startswith("SQL syntax error: "):
        return String("SQL_SYNTAX_ERROR")
    if reason.startswith("SQL bind error: "):
        return String("SQL_BIND_ERROR")
    if reason.startswith("SQL not supported: "):
        return String("SQL_NOT_SUPPORTED")
    return _upper_word_prefix(reason)


struct ShellRefusal(Copyable, Movable, Writable):
    """A statement the shell did not answer: the step that refused it and the
    whole message, `<step>: <reason>`. Written as its message."""

    var step: String
    """One of the `STEP_*` names, or `""` when the library named no step it
    knows (its message is kept whole)."""
    var message: String
    """The text a caller shows: `<step>: <reason>`, a parse refusal's ending
    ` at line <L>, column <C>`."""
    var position: Optional[SqlPosition]
    """Where the SQL text stopped parsing, for a refusal of step `parse`; none
    for every other step."""

    def __init__(
        out self,
        var step: String,
        var message: String,
        var position: Optional[SqlPosition],
    ):
        self.step = step^
        self.message = message^
        self.position = position^

    @staticmethod
    def at_step(step: String, reason: String) -> ShellRefusal:
        """The refusal of `step` with the step's own `reason`, unchanged."""
        return ShellRefusal(step, step + ": " + reason, None)

    @staticmethod
    def at_parse(reason: String, position: SqlPosition) -> ShellRefusal:
        """The refusal of step `parse`: the parser's `reason`, then where the
        text stopped parsing."""
        return ShellRefusal(
            String(STEP_PARSE),
            String(STEP_PARSE) + ": " + reason + " at " + String(position),
            Optional(position.copy()),
        )

    @staticmethod
    def from_library(step: String, message: String) -> ShellRefusal:
        """A refusal libkomira reported: the step it named (`""` for none) and
        its message, already in the form `<step>: <reason>`, kept whole."""
        return ShellRefusal(step, message, None)

    def code(self) -> String:
        """The refusal's named code (`error_code` of its reason, the text
        after `<step>: `, or of the whole message when it does not start with
        its step); empty when it has none."""
        var head = self.step + ": "
        if self.step.byte_length() > 0 and self.message.startswith(head):
            return error_code(String(self.message[byte = head.byte_length() :]))
        return error_code(self.message)

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.message)
