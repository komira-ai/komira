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

    def write_to[W: Writer](self, mut writer: W):
        writer.write(self.message)
