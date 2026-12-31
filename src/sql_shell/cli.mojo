# =============================================================================
# sql_shell/cli.mojo -- komira-sql: the command line, the REPL, the exit status
# =============================================================================
#
# What `komira-sql` does, as a function of its arguments and three streams, so
# the program's `main` only forwards to `run_cli` and every path runs in a
# test of this package.
#
#   komira-sql [--format table|csv|arrow] [--libkomira PATH] [-c SQL | -f FILE]
#
# - `-c SQL` runs the statements of SQL, `-f FILE` those of the file, and the
#   program exits: 0 when every statement answered, 1 at the first refusal
#   (the statements after it do not run), 130 when a Ctrl-C stopped one.
# - With neither, it reads statements from its input (the REPL): a statement
#   runs once a `;` ends it, and the text after the last `;` waits for the
#   next line; at the end of the input that text runs too. A refusal is
#   printed and the next statement runs. When the input is a terminal, a
#   prompt (`komira> `, then `   ...> ` while a statement is unfinished) is
#   written to the output before each line. The program exits 0 at the end of
#   the input.
# - Ctrl-C: the program holds the SIGINT latch (`interrupt.SigintLatch`) from
#   its start, so a SIGINT never ends it unasked. A SIGINT that comes after
#   the text of a statement was read cancels that statement: its run, through
#   komira_plan_stream_run's run handle, or, when it has not started, the
#   statement itself. (In the REPL a statement's text counts as read when
#   the read of the line that ends it began, and a read begins when the
#   statements before it are done, so a SIGINT is never lost between them.)
#   The REPL then drops the rest of that input and reads again; `-c` and
#   `-f` exit 130. While the REPL waits for input, a first
#   Ctrl-C drops the unfinished statement, and a second one with no line
#   read in between exits 130.
# - Every answer is written to the output in the format `--format` names
#   (`output.mojo`). A refusal is written to the error stream as
#   `Error: <message>`, then a line naming its step, its code and, for a
#   parse refusal, the line and column it stopped at, each one it has.
# - libkomira is opened when the first statement runs, from `--libkomira
#   PATH`, by default by its file name from the loader's search path; a
#   library that does not open is printed as an error and the program exits
#   1. A run with no statement (an empty input) opens none and exits 0.
# - `CREATE TABLE AS` writes its table into a directory the program makes
#   under the system's temporary directory (`std.tempfile.mkdtemp`, which
#   follows the platform's TMPDIR) with the library, and removes, with every
#   file in it, before it exits; a process killed by another signal than
#   SIGINT leaves it.
# - A command line it does not take (an unknown flag, a flag with no value or
#   given twice, `-c` with `-f`, a word that is not a flag, a `--format` it
#   does not know) is refused on the error stream, naming it, and the program
#   exits 2. `-h` or `--help` writes the usage to the output and exits 0.
"""The command line of `komira-sql`: `run_cli` reads the flags, runs the
statements of `-c`, `-f` or the input, writes each answer and refusal, and
returns the exit status."""

from std.os import listdir, remove, rmdir
from std.tempfile import mkdtemp

from arrow.table import Table
from libc.fd_write_all import write_all_fd

from ._input import END, INTERRUPTED, ShellInput, is_terminal
from ._libkomira import SONAME
from .interrupt import SigintLatch, SigintMark
from .output import (
    FORMAT_ARROW,
    FORMAT_CSV,
    FORMAT_TABLE,
    arrow_stream,
    format_csv,
    format_table,
    output_formats,
)
from .refusal import STEP_EXECUTE, ShellRefusal
from .script import ScriptStatement, split_script
from .shell import SqlShell

comptime EXIT_OK = 0
"""Every statement answered (or, in the REPL, the input ended)."""
comptime EXIT_FAILED = 1
"""A statement of `-c` or `-f` was refused, or the program could not start
(libkomira, the file of `-f`, the table directory)."""
comptime EXIT_USAGE = 2
"""The command line was refused."""
comptime EXIT_INTERRUPTED = 130
"""A Ctrl-C stopped a statement of `-c` or `-f`, or two ended the REPL."""

comptime PROMPT = "komira> "
comptime CONTINUE_PROMPT = "   ...> "

comptime USAGE = (
    "Usage: komira-sql [--format table|csv|arrow] [--libkomira PATH] [-c SQL |"
    " -f FILE]\n"
    "\n"
    "Runs SQL against libkomira. With neither -c nor -f, reads statements"
    " from standard input.\n"
    "\n"
    "Options:\n"
    "  -c SQL            run the statements of SQL, then exit\n"
    "  -f FILE           run the statements of FILE, then exit\n"
    "  --format FORMAT   how answers are written: table (default), csv, or"
    " arrow (an Arrow IPC stream)\n"
    "  --libkomira PATH  the libkomira to open (default: libkomira by name,"
    " from the loader's search path)\n"
    "  -h, --help        print this help and exit\n"
)


struct CliOptions(Copyable, Movable):
    """The flags of one command line. `command` is the text of `-c`, `file`
    the path of `-f`; at most one of them is given."""

    var command: Optional[String]
    var file: Optional[String]
    var format: String
    var libkomira: String
    var help: Bool

    def __init__(out self):
        self.command = None
        self.file = None
        self.format = String(FORMAT_TABLE)
        self.libkomira = String(SONAME)
        self.help = False


def _value(args: List[String], mut i: Int, flag: String) raises -> String:
    """The value of the flag at `args[i]`: after `=` in `--flag=value`, else
    the next argument (moving `i` past it). Raises naming the flag when there
    is none."""
    var arg = args[i]
    var eq = arg.find("=").or_else(-1)
    if arg.startswith("--") and eq >= 0:
        return String(arg[byte = eq + 1 :])
    if i + 1 >= len(args):
        raise Error("the flag '" + flag + "' needs a value")
    i += 1
    return args[i].copy()


def parse_args(args: List[String]) raises -> CliOptions:
    """The flags of `args` (the arguments after the program's name). Raises
    the text that refuses them: an unknown flag or a word that is not one, a
    flag without its value or given twice, `-c` with `-f`, or a `--format`
    that is not `table`, `csv` or `arrow`."""
    var opts = CliOptions()
    var given = List[String]()
    var i = 0
    while i < len(args):
        var arg = args[i]
        var eq = arg.find("=").or_else(-1)
        var name = String(arg[byte=0:eq]) if arg.startswith("--") and eq >= 0 else arg.copy()
        if name == "-h" or name == "--help":
            opts.help = True
            i += 1
            continue
        if name != "-c" and name != "-f" and name != "--format" and name != "--libkomira":
            if arg.startswith("-"):
                raise Error("unknown flag '" + arg + "'")
            raise Error("unexpected argument '" + arg + "'")
        if name in given:
            raise Error("the flag '" + name + "' was given twice")
        given.append(name)
        var value = _value(args, i, name)
        if name == "-c":
            opts.command = value^
        elif name == "-f":
            opts.file = value^
        elif name == "--format":
            if value not in output_formats():
                raise Error(
                    "the flag '--format' takes table, csv or arrow, not '" + value + "'"
                )
            opts.format = value^
        else:
            opts.libkomira = value^
        i += 1
    if opts.command and opts.file:
        raise Error("the flags '-c' and '-f' cannot be used together")
    return opts^


struct ShellStreams(Movable):
    """Where the shell reads its input and writes its answers and errors: the
    descriptors `input_fd`, `out_fd` and `err_fd`. An `out_fd` or `err_fd` of
    -1 keeps what is written in `out` or `err` instead. The descriptors are
    the caller's; nothing here closes them."""

    var input_fd: Int32
    var out_fd: Int32
    var err_fd: Int32
    var out: List[UInt8]
    """What was written to the output, when `out_fd` is -1."""
    var err: String
    """What was written to the error stream, when `err_fd` is -1."""
    var terminal: Bool
    """Whether the input is a terminal, which the REPL writes its prompts
    to the output for (and a newline after a Ctrl-C at one). Set from
    isatty(`input_fd`) when the streams are made."""

    def __init__(out self, input_fd: Int32, out_fd: Int32, err_fd: Int32):
        self.input_fd = input_fd
        self.out_fd = out_fd
        self.err_fd = err_fd
        self.out = List[UInt8]()
        self.err = String("")
        self.terminal = is_terminal(input_fd)

    @staticmethod
    def process() -> ShellStreams:
        """The process's standard input, output and error."""
        return ShellStreams(0, 1, 2)

    def write_out(mut self, bytes: Span[UInt8, _]) raises:
        """Writes `bytes` to the output, every byte. Raises when the output
        cannot be written."""
        if self.out_fd < 0:
            self.out.extend(bytes)
            return
        _ = write_all_fd(self.out_fd, bytes, "komira-sql: the output")

    def write_text(mut self, text: String) raises:
        """Writes `text` to the output."""
        self.write_out(text.as_bytes())

    def write_err(mut self, text: String) raises:
        """Writes `text` to the error stream. Raises when it cannot be
        written."""
        if self.err_fd < 0:
            self.err += text
            return
        _ = write_all_fd(self.err_fd, text.as_bytes(), "komira-sql: the error stream")


def refusal_text(r: ShellRefusal) -> String:
    """How a refusal is written: `Error: <message>`, then, when the refusal
    has any, a line `  step <s>, code <c>, line <l>, column <n>` with the
    parts it has."""
    var out = "Error: " + r.message + "\n"
    var parts = List[String]()
    if r.step.byte_length() > 0:
        parts.append("step " + r.step)
    var code = r.code()
    if code.byte_length() > 0:
        parts.append("code " + code)
    if r.position:
        parts.append(String(r.position.value()))
    if len(parts) == 0:
        return out^
    var line = String("  ")
    for i in range(len(parts)):
        if i > 0:
            line += ", "
        line += parts[i]
    return out + line + "\n"


def _interrupted_before_run() -> ShellRefusal:
    """The refusal of a statement a Ctrl-C stopped before it ran, in the form
    of the library's own cancel (`QUERY_CANCELLED: execute: ...`)."""
    return ShellRefusal.from_library(
        String(STEP_EXECUTE),
        "QUERY_CANCELLED: execute: the statement was interrupted (Ctrl-C) before it ran",
    )


def _write_answer(mut streams: ShellStreams, var answer: Table, format: String) raises:
    """Writes `answer` in `format`. Raises when it cannot be written in it."""
    if format == FORMAT_ARROW:
        var bytes = arrow_stream(answer^)
        streams.write_out(Span(bytes))
    elif format == FORMAT_CSV:
        streams.write_text(format_csv(answer))
    else:
        streams.write_text(format_table(answer))


# What one statement came to.
comptime _ANSWERED = 0
comptime _REFUSED = 1
comptime _CANCELLED = 2
comptime _NOT_STARTED = 3
"""libkomira did not open or the table directory could not be made."""


struct _Session(Movable):
    """The shell and its table directory, made when the first statement
    runs: a run with no statement (the REPL at the end of an empty input)
    opens no library."""

    var library: String
    var shell: Optional[SqlShell]
    var dir: String
    """The table directory, "" until it is made."""

    def __init__(out self, library: String):
        self.library = library
        self.shell = None
        self.dir = String("")

    def open(mut self, mut streams: ShellStreams) raises -> Bool:
        """Opens libkomira and makes the table directory, once; whether the
        shell can run. A failure is written to the error stream."""
        if self.shell:
            return True
        try:
            self.shell = SqlShell(self.library)
        except e:
            streams.write_err("Error: " + String(e) + "\n")
            return False
        try:
            self.dir = mkdtemp(prefix="komira-sql-")
        except e:
            self.shell = None
            streams.write_err("Error: cannot make the table directory: " + String(e) + "\n")
            return False
        self.shell.value().use_table_dir(self.dir)
        return True

    def close(mut self):
        """Drops the shell and removes the table directory with its files."""
        self.shell = None
        if self.dir.byte_length() > 0:
            _remove_dir(self.dir)
            self.dir = String("")


def _run_statement(
    mut session: _Session,
    mut streams: ShellStreams,
    statement: ScriptStatement,
    format: String,
    mark: SigintMark,
) raises -> Int:
    """Runs one statement, cancelled by a SIGINT after `mark`, and writes its
    answer or its refusal: _ANSWERED, _REFUSED, _CANCELLED (a refusal while
    a SIGINT came after `mark`) or _NOT_STARTED. Raises when the output cannot
    be written."""
    if mark.since() > 0:
        streams.write_err(refusal_text(_interrupted_before_run()))
        return _CANCELLED
    if not session.open(streams):
        return _NOT_STARTED
    var answer: Table
    try:
        answer = session.shell.value().run(statement.parser_text(), Optional(mark.copy()))
    except r:
        streams.write_err(refusal_text(r))
        if mark.since() > 0:
            return _CANCELLED
        return _REFUSED
    try:
        _write_answer(streams, answer^, format)
    except e:
        streams.write_err("Error: " + String(e) + "\n")
        return _REFUSED
    return _ANSWERED


def _run_script(
    mut session: _Session,
    mut streams: ShellStreams,
    text: String,
    format: String,
    mark: SigintMark,
) raises -> Int:
    """Runs every statement of `text` (`-c`, `-f`) until one is refused or
    cancelled; the exit status."""
    var statements = split_script(text).all_statements()
    for i in range(len(statements)):
        var came = _run_statement(session, streams, statements[i], format, mark)
        if came == _CANCELLED:
            return EXIT_INTERRUPTED
        if came != _ANSWERED:
            return EXIT_FAILED
    return EXIT_OK


def _repl(
    mut session: _Session,
    mut streams: ShellStreams,
    format: String,
    latch: SigintLatch,
) raises -> Int:
    """Reads statements from the input and runs each; the exit status."""
    var terminal = streams.terminal
    var input = ShellInput(streams.input_fd)
    var pending = String("")
    var idle = latch.start()
    var idle_sigints = 0
    while True:
        if terminal:
            var prompt = PROMPT if pending.byte_length() == 0 else CONTINUE_PROMPT
            streams.write_text(String(prompt))
        var line = input.next_line(idle)
        if line.kind == INTERRUPTED:
            idle_sigints += idle.since()
            if terminal:
                streams.write_text(String("\n"))
            if idle_sigints >= 2:
                return EXIT_INTERRUPTED
            pending = String("")
            idle = latch.mark()
            continue
        # A SIGINT since this read began cancels what the line completes,
        # even one that came while the line was being taken.
        var mark = idle.copy()
        idle_sigints = 0
        var statements: List[ScriptStatement]
        if line.kind == END:
            statements = split_script(pending).all_statements()
            pending = String("")
        else:
            pending += line.text
            var split = split_script(pending)
            statements = split.statements.copy()
            pending = String("") if split.rest_is_blank else split.rest.text.copy()
        for i in range(len(statements)):
            var came = _run_statement(session, streams, statements[i], format, mark)
            if came == _NOT_STARTED:
                return EXIT_FAILED
            if came == _CANCELLED:
                pending = String("")
                # That SIGINT is spent on the cancel: count from here.
                idle = latch.mark()
                break
        if line.kind == END:
            return EXIT_OK
        # Otherwise `idle` stays: a SIGINT that came while the answers were
        # written cancels the next statement, or counts as one at the prompt.


def _remove_dir(dir: String):
    """Removes the directory `dir` and every file in it; what cannot be
    removed is left."""
    try:
        var names = listdir(dir)
        for i in range(len(names)):
            try:
                remove(dir + "/" + names[i])
            except:
                pass
        rmdir(dir)
    except:
        pass


def run_cli(args: List[String], mut streams: ShellStreams, latch: SigintLatch) -> Int:
    """Runs `komira-sql` with the arguments `args` (after the program's name)
    over `streams`, with the SIGINT latch `latch` held by the caller; the exit
    status (EXIT_OK, EXIT_FAILED, EXIT_USAGE or EXIT_INTERRUPTED)."""
    try:
        return _run_cli(args, streams, latch)
    except e:
        # The output or the error stream could not be written: say so where
        # it still can be, and fail.
        try:
            streams.write_err("Error: " + String(e) + "\n")
        except:
            pass
        return EXIT_FAILED


def _run_cli(args: List[String], mut streams: ShellStreams, latch: SigintLatch) raises -> Int:
    var opts: CliOptions
    try:
        opts = parse_args(args)
    except e:
        streams.write_err("komira-sql: " + String(e) + "\n" + USAGE)
        return EXIT_USAGE
    if opts.help:
        streams.write_text(String(USAGE))
        return EXIT_OK
    var text = String("")
    if opts.command:
        text = opts.command.value().copy()
    elif opts.file:
        try:
            with open(opts.file.value(), "r") as f:
                text = f.read()
        except e:
            streams.write_err("Error: cannot read " + opts.file.value() + ": " + String(e) + "\n")
            return EXIT_FAILED
    var session = _Session(opts.libkomira)
    var status = EXIT_FAILED
    try:
        if opts.command or opts.file:
            status = _run_script(session, streams, text, opts.format, latch.start())
        else:
            status = _repl(session, streams, opts.format, latch)
    except e:
        session.close()
        raise e^
    session.close()
    return status
