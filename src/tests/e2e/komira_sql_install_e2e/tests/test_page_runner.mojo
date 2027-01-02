# =============================================================================
# page.mojo: a page's console blocks read into commands, and the commands
# that touch only files run
# =============================================================================
#
# No program runs here: test_docs_page.mojo runs the komira-sql commands of
# the shell's page with the installed program. These tests hold the runner's
# own reading, so a page the runner misreads cannot pass there unnoticed.
#
# What each test proves:
#   * test_words_split_as_a_shell_splits_them: plain words, '...' and "..."
#     strings (a space and the other quote kept inside, quotes joined to a
#     word) and `<` as a word of its own.
#   * test_words_a_shell_would_change_are_refused: a `$` in "...", a `|`,
#     and a quote not closed are refused with their exact text.
#   * test_a_page_reads_into_commands: only ```console blocks are read; a
#     `cat > NAME << 'EOF'`, a komira-sql run with its arguments and `< NAME`,
#     an `echo $?` and a `cat NAME` become commands of their kind, each with
#     its page line and the text after it.
#   * test_a_page_is_refused_naming_its_line: a block that starts with
#     output, an unknown command, a `cat >` with no `EOF`, output after a
#     `cat >`, an `echo $?` after no run, a `<` not followed by one name, a
#     word a shell would change and a block not closed are each refused with
#     the exact text, naming the page's line.
#   * test_files_are_written_and_shown: run_page writes a `cat >` file and a
#     `cat NAME` of it passes; a `cat NAME` showing other text, or of a file
#     that is not there, is refused with the exact text.
from std.os import mkdir
from std.testing import TestSuite, assert_equal

from komira_sql_install_e2e import RUN, SHOW_FILE, STATUS, WRITE_FILE, parse_page, run_page, split_words
from runtime_paths import test_tmpdir


def _words(text: String) raises -> List[String]:
    return split_words(text)


def _word_refusal(text: String) -> String:
    try:
        _ = split_words(text)
    except e:
        return String(e)
    return String("not refused")


def _page_refusal(text: String) -> String:
    try:
        _ = parse_page("p.md", text)
    except e:
        return String(e)
    return String("not refused")


def test_words_split_as_a_shell_splits_them() raises:
    var w = _words("komira-sql --format=csv -c \"SELECT 'a b' AS x\" < in.sql")
    assert_equal(len(w), 6)
    assert_equal(w[0], "komira-sql")
    assert_equal(w[1], "--format=csv")
    assert_equal(w[2], "-c")
    assert_equal(w[3], "SELECT 'a b' AS x")
    assert_equal(w[4], "<")
    assert_equal(w[5], "in.sql")
    var q = _words("-c 'say \"hi\"' a'b c'd")
    assert_equal(len(q), 3)
    assert_equal(q[1], "say \"hi\"")
    assert_equal(q[2], "ab cd")


def test_words_a_shell_would_change_are_refused() raises:
    assert_equal(_word_refusal("-c \"SELECT $HOME\""), "a double-quoted string holds $, which a shell would change")
    assert_equal(_word_refusal("a | b"), "the character | is not one this runner reads")
    assert_equal(_word_refusal("-c \"open"), "a quoted string is not closed")


def test_a_page_reads_into_commands() raises:
    var page = (
        "intro\n```console\n$ cat > a.csv << 'EOF'\nx\n1\nEOF\n"
        + "$ komira-sql --format csv -c \"SELECT 1 AS x\" < a.csv\nx\n1\n"
        + "$ echo $?\n0\n$ cat a.csv\nx\n1\n```\n```sh\n$ not read\n```\n"
    )
    var c = parse_page("p.md", page)
    assert_equal(len(c), 4)
    assert_equal(c[0].kind, WRITE_FILE)
    assert_equal(c[0].line, 3)
    assert_equal(c[0].file, "a.csv")
    assert_equal(c[0].text, "x\n1\n")
    assert_equal(c[1].kind, RUN)
    assert_equal(c[1].line, 7)
    assert_equal(len(c[1].args), 4)
    assert_equal(c[1].args[0], "--format")
    assert_equal(c[1].args[3], "SELECT 1 AS x")
    assert_equal(c[1].file, "a.csv")
    assert_equal(c[1].text, "x\n1\n")
    assert_equal(c[2].kind, STATUS)
    assert_equal(c[2].text, "0\n")
    assert_equal(c[3].kind, SHOW_FILE)
    assert_equal(c[3].line, 12)
    assert_equal(c[3].file, "a.csv")
    assert_equal(c[3].text, "x\n1\n")


def test_a_page_is_refused_naming_its_line() raises:
    assert_equal(
        _page_refusal("```console\nhello\n```\n"),
        "p.md:2: a console block starts with output, not a `$ ` command: hello",
    )
    assert_equal(
        _page_refusal("```console\n$ cat > a << 'EOF'\nEOF\n```\n```console\nhello\n```\n"),
        "p.md:6: a console block starts with output, not a `$ ` command: hello",
    )
    assert_equal(_page_refusal("```console\n$ ls -l\n```\n"), "p.md:2: not a command this runner knows: ls -l")
    assert_equal(
        _page_refusal("```console\n$ cat > a << 'EOF'\nx\n```\n"),
        "p.md:2: no `EOF` line ends it: cat > a << 'EOF'",
    )
    assert_equal(
        _page_refusal("```console\n$ cat > a << 'EOF'\nEOF\nstray\n```\n"),
        "p.md:4: output after `cat > ...`, which writes none: stray",
    )
    assert_equal(_page_refusal("```console\n$ echo $?\n0\n```\n"), "p.md:2: `echo $?` does not follow a komira-sql run")
    assert_equal(
        _page_refusal("```console\n$ komira-sql < a b\n```\n"),
        "p.md:2: `<` is not followed by one file name, last: komira-sql < a b",
    )
    assert_equal(
        _page_refusal("```console\n$ komira-sql -c \"$X\"\n```\n"),
        "p.md:2: a double-quoted string holds $, which a shell would change: komira-sql -c \"$X\"",
    )
    assert_equal(_page_refusal("```console\n$ cat a\n"), "p.md:1: the console block is not closed")


def test_files_are_written_and_shown() raises:
    var dir = test_tmpdir() + "/files"
    mkdir(dir)
    var good = parse_page("p.md", "```console\n$ cat > a.txt << 'EOF'\none\nEOF\n$ cat a.txt\none\n```\n")
    assert_equal(run_page("p.md", good, "komira-sql is not run", dir), 0)
    var other = parse_page("p.md", "```console\n$ cat > b.txt << 'EOF'\none\nEOF\n$ cat b.txt\ntwo\n```\n")
    var refused = String("not refused")
    try:
        _ = run_page("p.md", other, "komira-sql is not run", dir)
    except e:
        refused = String(e)
    assert_equal(refused, "p.md:5: `cat b.txt` holds:\none\nthe page shows:\ntwo\n")
    var absent = parse_page("p.md", "```console\n$ cat c.txt\nx\n```\n")
    refused = String("not refused")
    try:
        _ = run_page("p.md", absent, "komira-sql is not run", dir)
    except e:
        refused = String(e)
    assert_equal(refused, "p.md:2: `cat c.txt`: there is no c.txt")


def main() raises:
    var suite = TestSuite()
    suite.test[test_words_split_as_a_shell_splits_them]()
    suite.test[test_words_a_shell_would_change_are_refused]()
    suite.test[test_a_page_reads_into_commands]()
    suite.test[test_a_page_is_refused_naming_its_line]()
    suite.test[test_files_are_written_and_shown]()
    suite^.run()
