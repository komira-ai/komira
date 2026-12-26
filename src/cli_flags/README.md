# cli_flags

A flag parser for command-line programs: a program declares its `--name`
flags and its subcommands, and `parse` reads the arguments into values read
by name, or refuses them with the text to print and the exit status.

- `Command(name, about)` is a program or one of its subcommands. `flag` adds
  a flag, `subcommand` a subcommand (they nest), `with_version` a
  `--version`, and `requires_subcommand` refuses a command line that names
  no subcommand. `parse(args)` reads the arguments after the program's name;
  `help()` is the text `--help` prints.
- `Flag` is one long flag. `Flag.switch` takes no value; `Flag.string`,
  `Flag.integer` (signed 64-bit), `Flag.unsigned` (unsigned 64-bit) and
  `Flag.choice` (one of a list of words) take one, as `--name value` or
  `--name=value`, which read the same. Then `value("URL")` names the
  placeholder, `default(text)` gives the value when the flag is not given,
  and `required()`, `repeatable()` (every value kept, in order), `hidden()`
  (read but not shown), `conflicts_with(name)` and `requires(name)` set its
  rules.
- `Parsed` holds the flags of a parsed command line: `switch`, `string`,
  `integer` and `unsigned` read one value, `strings`, `integers` and
  `unsigneds` every value, `has` and `given` tell a default from a given
  value, `subcommand_name` and `subcommand()` reach the subcommand's flags.
  `value_error(name, reason)` is the error for a value the program itself
  refuses after the parse (a duration, say), written as the parser writes
  one.
- `CliError` is what `parse` raises instead of returning: `kind` (a
  `CliErrorKind`), `argument` (the argument it names, as typed), `text` (the
  whole text to print) and `exit_status`: 0 for the help and the version
  (`to_stdout()`), 2 for a refused command line, 1 for the program's own
  mistake (`MISUSE`: a wrong declaration, or reading a flag it did not
  declare or as another kind). `exit_with(error)` prints the text and ends
  the process with that status.

The help and every refusal follow the default text of `clap` 4, the Rust
parser this package stands in for: the usage line with the required flags,
the subcommands with `help` last, the visible flags with
`[default: ...]` and `[possible values: ...]`, `-h, --help` and
`-V, --version` last, and messages such as
`error: unexpected argument '--bogus' found`. Integers are refused with
Rust's reasons (`invalid digit found in string`, ...). One part of `clap`'s
text is left out: the `tip: a similar argument exists: '--json'` line it adds
when an unknown flag or subcommand is close to a declared one.

What is read, and how:

- Left to right. `--help` or `-h` answers with the help of the command
  reached so far; an argument refused before it wins.
- In `--name value`, a value that starts with `-` (other than `-` alone) is
  taken as a missing value, as `clap` takes it; `--name=-5` gives any value.
- A word names a subcommand; every argument after it belongs to the
  subcommand. `help` followed by subcommand words answers with their help.
  There are no positional arguments.
- After the last argument: a missing required subcommand, then conflicting
  flags, then missing required flags (all listed), checked in the
  subcommand before its parent.

The package reads only the arguments it is given: no environment variable,
file or clock.

## Examples

Declaring a program and reading its flags:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from cli_flags import Command, Flag

var program = (
    Command("store", "Serves the store")
    .with_version("1.2.0")
    .flag(Flag.string("listen", "The address to listen on").value("ADDR").required())
    .flag(Flag.unsigned("workers", "Worker threads").default("4"))
    .flag(Flag.string("peer", "A peer to join; may repeat").value("URL").repeatable())
    .flag(Flag.switch("json", "Log one JSON object per line"))
)
var args: List[String] = [
    "--listen=192.0.2.10:7300", "--peer", "a.example", "--peer=b.example", "--json"
]
var flags = program.parse(args)
assert_equal(flags.string("listen"), "192.0.2.10:7300")
assert_equal(flags.unsigned("workers"), 4)
assert_equal(len(flags.strings("peer")), 2)
assert_equal(flags.strings("peer")[1], "b.example")
assert_true(flags.switch("json"))
```

An unknown flag is refused with exit status 2 and its name; a program's
`main` hands the error to `exit_with`:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo
from cli_flags import CliErrorKind, Command, Flag

var program = Command("store").flag(Flag.switch("json", "Log as JSON"))
var args: List[String] = ["--bogus"]
var text = String()
var status = 0
try:
    _ = program.parse(args)
except e:
    # A program calls `exit_with(e)` here.
    text = e.text
    status = e.exit_status
assert_equal(status, 2)
assert_equal(
    text,
    "error: unexpected argument '--bogus' found\n\n"
    + "Usage: store [OPTIONS]\n\n"
    + "For more information, try '--help'.\n",
)
```

A program with subcommands: each command reads its own flags, a required
subcommand that is missing is refused with the list of subcommands, and
`help()` is what `--help` prints:

<!-- mojo-hidden from std.testing import assert_equal, assert_true -->
```mojo
from cli_flags import CliErrorKind, Command, Flag

var program = (
    Command("jobs", "Runs and reads jobs")
    .flag(Flag.string("server", "The server").value("URL").required())
    .subcommand(
        Command("get", "Shows one job").flag(
            Flag.unsigned("id", "The job's id").required()
        )
    )
    .subcommand(Command("run", "Starts a job"))
    .requires_subcommand()
)
var args: List[String] = ["--server=https://jobs.example", "get", "--id", "42"]
var flags = program.parse(args)
assert_equal(flags.string("server"), "https://jobs.example")
assert_equal(flags.subcommand_name(), "get")
assert_equal(flags.subcommand().unsigned("id"), 42)

var help = program.help()
assert_true(help.startswith("Runs and reads jobs\n\nUsage: jobs [OPTIONS] --server <URL> <COMMAND>\n"))
assert_true("  get   Shows one job\n" in help)

var kind = CliErrorKind.HELP
var text = String()
try:
    var bare: List[String] = ["--server=https://jobs.example"]
    _ = program.parse(bare)
except e:
    kind = e.kind
    text = e.text
assert_true(kind == CliErrorKind.MISSING_SUBCOMMAND)
assert_true(text.startswith(
    "error: 'jobs' requires a subcommand but one was not provided\n"
    + "  [subcommands: get, run, help]\n"
))
```
