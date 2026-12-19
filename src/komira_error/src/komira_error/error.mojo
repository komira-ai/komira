"""The stages of a query, the error every Mojo komira package raises, and the
table from the library's step and code to a stage.

A query goes through six stages, and an error belongs to the one it failed in:

| stage           | what failed                                             | the library's steps                                  |
|-----------------|---------------------------------------------------------|------------------------------------------------------|
| `SETUP`         | before a query runs: the library, a context, an argument | none, with any code but a plan-decoding one          |
| `PARSE`         | reading the SQL text or a plan's bytes                  | `parse`; none with a `PLAN_WIRE_*` code              |
| `BIND`          | resolving names, types and sources                      | `bind`                                               |
| `OPTIMIZE`      | optimizing the logical plan                             | `optimize`                                           |
| `PHYSICAL_PLAN` | building the physical plan                              | `lower`                                              |
| `RUNTIME`       | running it                                              | `execute`                                            |

The library reports a refusal's step as a name (`parse`, `bind`, `optimize`,
`lower`, `execute`) or none, and its code as a name or none. `stage_of` maps the
two to a stage, and is the only place that does.
"""

# The codes a Mojo komira package raises itself, each at the stage named. The
# library's own codes (`SQL_SYNTAX_ERROR`, `PARQUET_GLOB_NO_MATCH`, ...) keep
# their names and come from the library.

# SETUP: an argument refused before any call (an option below 1, a string that
# holds a NUL byte, an empty location).
comptime ARGUMENT_INVALID: StaticString = "ARGUMENT_INVALID"
# BIND: a frame names a column its input does not have.
comptime COLUMN_NOT_FOUND: StaticString = "COLUMN_NOT_FOUND"
# SETUP: the library answered no context (the engine did not start).
comptime CONTEXT_NOT_CREATED: StaticString = "CONTEXT_NOT_CREATED"
# SETUP: the CPU lacks a feature the library was built for.
comptime CPU_UNSUPPORTED: StaticString = "CPU_UNSUPPORTED"
# BIND: a frame's expression this package does not build a plan for (an
# operator over a column type it has no rule for, an aggregate where none may
# be), named with the spelling that works.
comptime EXPRESSION_UNSUPPORTED: StaticString = "EXPRESSION_UNSUPPORTED"
# SETUP: the library file could not be opened, or the CPU's features could not
# be read to decide whether it can be.
comptime LIBRARY_NOT_LOADED: StaticString = "LIBRARY_NOT_LOADED"
# SETUP: the library reports an ABI version this package cannot use, or lacks
# a call its version promises.
comptime LIBRARY_VERSION_UNSUPPORTED: StaticString = "LIBRARY_VERSION_UNSUPPORTED"
# BIND: two output columns of one frame verb have the same name.
comptime NAME_DUPLICATED: StaticString = "NAME_DUPLICATED"
# RUNTIME: the query ran, and its answer could not be read; BIND: a source's
# bytes from the library could not be read.
comptime RESULT_NOT_READ: StaticString = "RESULT_NOT_READ"


@fieldwise_init
struct Stage(Equatable, ImplicitlyCopyable, Writable):
    """Where a query failed: one of the six values below. It writes its name
    (`SETUP`, `PARSE`, ...)."""

    var _value: Int

    comptime SETUP = Stage(0)
    comptime PARSE = Stage(1)
    comptime BIND = Stage(2)
    comptime OPTIMIZE = Stage(3)
    comptime PHYSICAL_PLAN = Stage(4)
    comptime RUNTIME = Stage(5)

    def __eq__(self, other: Self) -> Bool:
        return self._value == other._value

    def write_to(self, mut writer: Some[Writer]):
        if self._value == 1:
            writer.write("PARSE")
        elif self._value == 2:
            writer.write("BIND")
        elif self._value == 3:
            writer.write("OPTIMIZE")
        elif self._value == 4:
            writer.write("PHYSICAL_PLAN")
        elif self._value == 5:
            writer.write("RUNTIME")
        else:
            writer.write("SETUP")


struct KomiraError(Copyable, Movable, Writable):
    """The error every Mojo komira package raises.

    `stage` says where the query failed. `code` is the library's code for the
    refusal (or a code of this package's, above), and none when there is no
    code. `step` is the library's step name and `status` the C call's status,
    when the error came through the C interface. It writes its message, the
    library's text unchanged when the library refused.
    """

    var stage: Stage
    var code: Optional[String]
    var step: Optional[String]
    var status: Optional[Int]
    var message: String

    def __init__(
        out self,
        stage: Stage,
        var message: String,
        *,
        var code: Optional[String] = None,
        var step: Optional[String] = None,
        status: Optional[Int] = None,
    ):
        self.stage = stage
        self.message = message^
        self.code = code^
        self.step = step^
        self.status = status

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self.message)


def stage_of(step: Optional[String], code: Optional[String]) -> Stage:
    """The stage of a refusal the library reported at `step` with `code`.

    A step name gives its stage: `parse` PARSE, `bind` BIND, `optimize`
    OPTIMIZE, `lower` PHYSICAL_PLAN, `execute` RUNTIME. With no step (or a name
    this table does not know), a `PLAN_WIRE_*` code is the decoding of a plan's
    bytes, PARSE, and anything else is SETUP: the library was given an argument
    it refuses before any step runs (a NULL or too-large argument, a codec
    library that cannot load).
    """
    if step:
        ref name = step.value()
        if name == "parse":
            return Stage.PARSE
        if name == "bind":
            return Stage.BIND
        if name == "optimize":
            return Stage.OPTIMIZE
        if name == "lower":
            return Stage.PHYSICAL_PLAN
        if name == "execute":
            return Stage.RUNTIME
    if code and code.value().startswith("PLAN_WIRE_"):
        return Stage.PARSE
    return Stage.SETUP
