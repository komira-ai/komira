# =============================================================================
# komira_sql_install_e2e/page.mojo -- the console blocks of a page, run
# =============================================================================
#
# A page's ```console blocks are sessions at a shell: each line that starts
# `$ ` is a command, and the lines after it, up to the next command or the
# end of the block, are what it writes. `parse_page` reads them into
# `PageCommand`s and `run_page` runs them in one directory, in order, with
# the program it is given. The commands it knows are the four the shell's
# page (docs/sql_shell.md) uses, each meaning what a POSIX shell makes of it:
#
#   cat > NAME << 'EOF'   the lines up to a line `EOF` are written to NAME
#   cat NAME              NAME's bytes must be the lines shown
#   komira-sql ARGS       the program runs with ARGS, its standard input
#     [< NAME]            NAME or nothing; its standard output followed by
#                         its standard error must be the lines shown; a run
#                         no `echo $?` follows must exit 0
#   echo $?               the exit status of the komira-sql run before it
#
# An argument is a word of letters, digits and `_./=-`, or a quoted string:
# '...' taken as it is, or "..." holding no `\`, `$` or backquote, whose
# meaning a shell would change. Any other command, word or character is
# refused, naming the page's line, so the page shows nothing a reader
# would run differently. NAME is a file name with no directory.
"""The ```console blocks of a page, read and run against a program."""

from std.os.path import exists

from supervisor import ChildSpec, Supervisor

comptime WRITE_FILE = 0
"""`cat > NAME << 'EOF'`: `text` is written to `file`."""
comptime SHOW_FILE = 1
"""`cat NAME`: `file` must hold `text`."""
comptime RUN = 2
"""`komira-sql ARGS [< NAME]`: `args`, `file` (the input, or empty), and
`text`, its output."""
comptime STATUS = 3
"""`echo $?`: `text` is the status of the run before it and a newline."""


@fieldwise_init
struct PageCommand(Copyable, Movable):
    """One command of a console block: its kind, the page's line of it, the
    command as written, and what the kind says of `file`, `args` and
    `text`."""

    var kind: Int
    var line: Int
    var command: String
    var file: String
    var args: List[String]
    var text: String


def _where(page: String, line: Int) -> String:
    return page + ":" + String(line) + ": "


def _is_word_byte(b: UInt8) -> Bool:
    if b >= UInt8(ord("a")) and b <= UInt8(ord("z")):
        return True
    if b >= UInt8(ord("A")) and b <= UInt8(ord("Z")):
        return True
    if b >= UInt8(ord("0")) and b <= UInt8(ord("9")):
        return True
    return b == UInt8(ord("_")) or b == UInt8(ord(".")) or b == UInt8(ord("/")) or b == UInt8(ord("=")) or b == UInt8(ord("-"))


def split_words(text: String) raises -> List[String]:
    """The words of a command as a shell splits it (the file header's
    grammar); `<` is a word of its own. Raises naming what it refuses."""
    var out = List[String]()
    var bytes = text.as_bytes()
    var n = len(bytes)
    var i = 0
    var space = UInt8(ord(" "))
    var single = UInt8(ord("'"))
    var double = UInt8(ord('"'))
    var less = UInt8(ord("<"))
    while i < n:
        var b = bytes[i]
        if b == space:
            i += 1
            continue
        if b == less:
            out.append("<")
            i += 1
            continue
        var word = String("")
        while i < n and bytes[i] != space:
            var c = bytes[i]
            if c == single or c == double:
                var close = i + 1
                while close < n and bytes[close] != c:
                    if c == double and (
                        bytes[close] == UInt8(ord("\\")) or bytes[close] == UInt8(ord("$")) or bytes[close] == UInt8(ord("`"))
                    ):
                        raise Error("a double-quoted string holds " + String(text[byte = close : close + 1]) + ", which a shell would change")
                    close += 1
                if close >= n:
                    raise Error("a quoted string is not closed")
                word += String(text[byte = i + 1 : close])
                i = close + 1
                continue
            if not _is_word_byte(c):
                raise Error("the character " + String(text[byte = i : i + 1]) + " is not one this runner reads")
            word += String(text[byte = i : i + 1])
            i += 1
        out.append(word^)
    return out^


def _plain_name(name: String) -> Bool:
    if name.byte_length() == 0 or name.find("/").or_else(-1) >= 0:
        return False
    for b in name.as_bytes():
        if not _is_word_byte(b):
            return False
    return True


def _command(page: String, line: Int, command: String) raises -> PageCommand:
    """The command of a `$ ` line, its text still empty."""
    if command == "echo $?":
        return PageCommand(STATUS, line, command, String(""), List[String](), String(""))
    var words: List[String]
    try:
        words = split_words(command)
    except e:
        raise Error(_where(page, line) + String(e) + ": " + command)
    if len(words) == 2 and words[0] == "cat" and _plain_name(words[1]):
        return PageCommand(SHOW_FILE, line, command, words[1].copy(), List[String](), String(""))
    if len(words) >= 1 and words[0] == "komira-sql":
        var args = List[String]()
        var input = String("")
        var i = 1
        while i < len(words):
            if words[i] == "<":
                if i + 2 != len(words) or not _plain_name(words[i + 1]):
                    raise Error(_where(page, line) + "`<` is not followed by one file name, last: " + command)
                input = words[i + 1].copy()
                break
            args.append(words[i].copy())
            i += 1
        return PageCommand(RUN, line, command, input^, args^, String(""))
    raise Error(_where(page, line) + "not a command this runner knows: " + command)


def _heredoc_name(command: String) -> String:
    """NAME of `cat > NAME << 'EOF'`, or empty when the command is not that."""
    var head = "cat > "
    var tail = " << 'EOF'"
    if not command.startswith(head) or not command.endswith(tail):
        return String("")
    var name = String(command[byte = head.byte_length() : command.byte_length() - tail.byte_length()])
    if not _plain_name(name):
        return String("")
    return name^


def parse_page(page: String, text: String) raises -> List[PageCommand]:
    """Every command of the ```console blocks of `text`, in order; `page`
    names it in refusals. Raises on a command this runner does not know, a
    block that does not start with a command, a `cat > NAME` with no `EOF`
    line, an `echo $?` that no komira-sql run comes before, or a block not
    closed."""
    var out = List[PageCommand]()
    var lines = text.split("\n")
    var inside = False
    var open_line = 0
    var i = 0
    var n = len(lines)
    while i < n:
        var line = String(lines[i])
        var number = i + 1
        i += 1
        if not inside:
            if line == "```console":
                inside = True
                open_line = number
            continue
        if line == "```":
            inside = False
            continue
        if not line.startswith("$ "):
            if len(out) == 0 or out[len(out) - 1].line < open_line:
                raise Error(_where(page, number) + "a console block starts with output, not a `$ ` command: " + line)
            if out[len(out) - 1].kind == WRITE_FILE:
                raise Error(_where(page, number) + "output after `cat > ...`, which writes none: " + line)
            out[len(out) - 1].text += line + "\n"
            continue
        var command = String(line[byte = 2:])
        var name = _heredoc_name(command)
        if name.byte_length() > 0:
            var body = String("")
            var closed = False
            while i < n:
                var l = String(lines[i])
                i += 1
                if l == "EOF":
                    closed = True
                    break
                body += l + "\n"
            if not closed:
                raise Error(_where(page, number) + "no `EOF` line ends it: " + command)
            out.append(PageCommand(WRITE_FILE, number, command, name^, List[String](), body^))
            continue
        var cmd = _command(page, number, command)
        if cmd.kind == STATUS and (len(out) == 0 or out[len(out) - 1].kind != RUN):
            raise Error(_where(page, number) + "`echo $?` does not follow a komira-sql run")
        out.append(cmd^)
    if inside:
        raise Error(_where(page, open_line) + "the console block is not closed")
    return out^


@fieldwise_init
struct Ran(Movable):
    """How a run of the program ended: its exit status (-1 when a signal
    ended it), its output and its error text."""

    var status: Int
    var out: String
    var err: String


def run_program(program: String, args: List[String], input: String, dir: String) raises -> Ran:
    """Runs `program` with `args` in `dir`, `input` on its standard input
    (then closed), with no environment but TMPDIR, `dir`: no library path
    and no PATH, so what it loads is what its own run path finds."""
    var spec = ChildSpec(program)
    for a in args:
        spec.with_arg(a)
    spec.set_env(["TMPDIR=" + dir])
    spec.set_cwd(dir)
    spec.set_stdin_pipe()
    spec.set_default_signals()
    var sup = Supervisor()
    if sup.spawn(spec) <= 0:
        raise Error("the program did not start: " + program)
    if input.byte_length() > 0:
        _ = sup.write_stdin(input)
    sup.close_stdin()
    var both = sup.drain_both(sup.stdout_fd(), sup.stderr_fd())
    var info = sup.wait_exit()
    sup.close()
    var status = Int(info.exit_code) if Int(info.signal) < 0 else -1
    return Ran(status, both[0], both[1])


def _read(path: String) raises -> String:
    with open(path, "r") as f:
        return f.read()


def _differs(page: String, cmd: PageCommand, what: String, got: String) -> Error:
    return Error(_where(page, cmd.line) + "`" + cmd.command + "` " + what + ":\n" + got + "the page shows:\n" + cmd.text)


def run_page(page: String, commands: List[PageCommand], program: String, dir: String) raises -> Int:
    """Runs `commands` in `dir`, in order, komira-sql being `program`, and
    returns how many komira-sql runs there were. Raises at the first command
    whose output is not the page's, naming its line, the output and the
    page's text, and at a run no `echo $?` follows that does not exit 0."""
    var runs = 0
    var last = Ran(0, String(""), String(""))
    for i in range(len(commands)):
        var cmd = commands[i].copy()
        if cmd.kind == WRITE_FILE:
            with open(dir + "/" + cmd.file, "w") as f:
                f.write(cmd.text)
        elif cmd.kind == SHOW_FILE:
            var path = dir + "/" + cmd.file
            if not exists(path):
                raise Error(_where(page, cmd.line) + "`" + cmd.command + "`: there is no " + cmd.file)
            var got = _read(path)
            if got != cmd.text:
                raise _differs(page, cmd, "holds", got)
        elif cmd.kind == RUN:
            var input = String("")
            if cmd.file.byte_length() > 0:
                var path = dir + "/" + cmd.file
                if not exists(path):
                    raise Error(_where(page, cmd.line) + "`" + cmd.command + "`: there is no " + cmd.file)
                input = _read(path)
            last = run_program(program, cmd.args, input, dir)
            runs += 1
            var got = last.out + last.err
            if got != cmd.text:
                raise _differs(page, cmd, "wrote", got)
            var checked = i + 1 < len(commands) and commands[i + 1].kind == STATUS
            if not checked and last.status != 0:
                raise Error(_where(page, cmd.line) + "`" + cmd.command + "` exited " + String(last.status) + " and no `echo $?` shows it")
        else:
            var got = String(last.status) + "\n"
            if got != cmd.text:
                raise _differs(page, cmd, "is", got)
    return runs
