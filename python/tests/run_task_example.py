"""Runs common-task cases (python/docs/tasks/<rank>-<slug>/, and with
`--run-sql` python/docs/sql_tasks/<rank>-<slug>/) against the installed wheel
and judges each.

    run_task_example.py --site <dir> [--host-lib <lib>]... --tasks-dir <dir>
        [--run-sql <run_sql.py>]
        (--task <rank>-<slug> | --probe <rank>-<slug>/<name>
         | --frames-only <rank>-<slug>)...

Run by wheel_install_run.py (python/install_test.bzl, `wheel_install_test`),
which installed komira's wheel and its requirements into `--site` and starts
this from an empty working directory outside the checkout. Each `--host-lib`
is opened by path first: the C++ runtime a user's system provides, which the
build workers do not (test_installed.py says the same). `--tasks-dir` holds
the task directories it runs (python/docs/tasks/BUCK: the task's own
`<task>__files`, or a refusal fixture's tree). `--run-sql` selects the SQL mode
(below) and names the `run_sql.py` it runs (python/docs/sql_tasks/BUCK).

Each `--task` and `--probe` case, in the order given, runs in this process
as `python <file>` runs it (`__name__` is "__main__"), from a new empty
directory of its own, so the files it makes are its own.

- `--task <t>` runs `<t>/example.py`. It must run to the end, and what it
  writes to stdout must be `<t>/expected_output.txt` byte for byte.
- `--probe <t>/<name>` runs `<t>/probe_<name>.py`, a program that shows
  what komira cannot do yet. It must raise, and the line `<Type>: <message>`
  of what it raised must be `<t>/probe_<name>.error.txt` (one line). Its
  stdout is not compared.
- `--frames-only <t>` reads `<t>/example.py` and does not run it: the
  example must run as frames alone, so its code (comments and strings aside)
  calls no method named `sql`, `register`, `register_<anything>` or
  `add_sql_binding`, the calls that reach SQL.

In the SQL mode a task directory holds `example.sql` (and probes
`probe_<name>.sql`) in place of the Python files, and a case runs `run_sql.py`,
the file the page shows, as `python run_sql.py` runs it, from a new empty
directory of its own that holds only `example.sql`, a copy of the task's file
(for a probe, of `probe_<name>.sql`):

- `--task <t>` must run to the end, and what `run_sql.py` writes to stdout must
  be `<t>/expected_output.txt` byte for byte.
- `--probe <t>/<name>` must fail, and the message of the failure must be
  `<t>/probe_<name>.error.txt` (one line). The message of a `komira.KomiraError`
  is the engine's, `str(e)`; any other error is written `<Type>: <message>`, so
  a fault of the harness is never taken for the engine's refusal.

Every case is judged. Each failure writes what it has (both texts, or the
traceback) to stderr; the run then fails with one line naming the first
failure by a file and a line a person can open, under `python/docs/tasks/`:

    AssertionError: <t>/expected_output.txt:<n>: expected <line>, printed <line>
    AssertionError: <t>/example.py:<n>: raised <Type>: <message>
    AssertionError: <t>/probe_<name>.error.txt:1: expected <line>, raised <line>
    AssertionError: <t>/probe_<name>.py: ran to the end, but probe_<name>.error.txt says it fails: ...
    AssertionError: <t>/example.py:<n>: calls .<method>(), and the example runs as frames alone
    AssertionError: <t>/example.py: cannot be read as Python: <Type>: <message>

and in the SQL mode, under `python/docs/sql_tasks/`:

    AssertionError: <t>/expected_output.txt:<n>: expected <line>, printed <line>
    AssertionError: <t>/example.sql: failed: <message>
    AssertionError: <t>/probe_<name>.sql: ran to the end, but probe_<name>.error.txt says it fails with <message>: ...
    AssertionError: <t>/probe_<name>.error.txt:1: expected <message>, failed with <message>

(`missing` stands for a line past the end of a text). A `wheel_install_test`
with `expect_failure` holds that line.
"""

import contextlib
import ctypes
import io
import os
import runpy
import shutil
import sys
import tokenize
import traceback

DISPLAY = "python/docs/tasks"
SQL_DISPLAY = "python/docs/sql_tasks"


def parse(argv):
    opts = {"host_lib": [], "cases": []}
    i = 0
    while i < len(argv):
        flag = argv[i]
        if i + 1 >= len(argv):
            raise SystemExit("run_task_example: flag {} needs a value".format(flag))
        value = argv[i + 1]
        if flag == "--host-lib":
            opts["host_lib"].append(value)
        elif flag in ("--task", "--probe", "--frames-only"):
            opts["cases"].append((flag[2:], value))
        elif flag in ("--site", "--tasks-dir", "--run-sql"):
            opts[flag[2:].replace("-", "_")] = value
        else:
            raise SystemExit("run_task_example: unknown flag {}".format(flag))
        i += 2
    if "tasks_dir" not in opts:
        raise SystemExit("run_task_example: --tasks-dir is required")
    if not opts["cases"]:
        raise SystemExit("run_task_example: at least one --task or --probe is required")
    return opts


def first_difference(got, want):
    """The line number (from 1) of the first line where the texts `got` and
    `want` differ, with each side's line (None past its end); None when the
    texts are equal."""
    if got == want:
        return None
    have, wanted = got.split("\n"), want.split("\n")
    n = 0
    while n < len(have) and n < len(wanted) and have[n] == wanted[n]:
        n += 1
    # Unequal texts split into unequal lists, so n is inside one of them.
    return n + 1, (have[n] if n < len(have) else None), (wanted[n] if n < len(wanted) else None)


def describe(line):
    return "missing" if line is None else repr(line)


def summary(e):
    """The line `<Type>: <message>` of an exception."""
    return "{}: {}".format(type(e).__name__, e)


def line_in(e, path):
    """The line of `path` the exception `e` passed through last, or None."""
    n = None
    for frame in traceback.extract_tb(e.__traceback__):
        if frame.filename == path:
            n = frame.lineno
    return n


def run_file(path, run_dir, sql=None):
    """Runs `path` from the new empty directory `run_dir`: what it printed,
    and the exception it raised or None. With `sql`, the path of a `.sql` file,
    `run_dir` first holds a copy of it named `example.sql`, and nothing else."""
    home = os.getcwd()
    os.mkdir(run_dir)
    if sql is not None:
        shutil.copyfile(sql, os.path.join(run_dir, "example.sql"))
    os.chdir(run_dir)
    out = io.StringIO()
    raised = None
    try:
        with contextlib.redirect_stdout(out):
            runpy.run_path(path, run_name="__main__")
    except Exception as e:  # what a case raises is judged below
        raised = e
    finally:
        os.chdir(home)
    return out.getvalue(), raised


def run_example(tasks_dir, task):
    """The failure line of the task's example, or None when it printed its
    expected text."""
    shown = "{}/{}".format(DISPLAY, task)
    path = os.path.join(tasks_dir, task, "example.py")
    with open(os.path.join(tasks_dir, task, "expected_output.txt"), encoding="utf-8") as f:
        want = f.read()
    got, raised = run_file(path, os.path.join(os.getcwd(), task))
    if raised is not None:
        sys.stderr.write("--- {}/example.py raised ---\n{}--- end ---\n".format(
            shown, "".join(traceback.format_exception(raised))))
        n = line_in(raised, path)
        where = "example.py" if n is None else "example.py:{}".format(n)
        return "{}/{}: raised {}".format(shown, where, summary(raised))
    diff = first_difference(got, want)
    if diff is None:
        return None
    n, a, b = diff
    sys.stderr.write("--- {} expected ---\n{}--- printed ---\n{}--- end ---\n".format(shown, want, got))
    return "{}/expected_output.txt:{}: expected {}, printed {}".format(shown, n, describe(b), describe(a))


def run_probe(tasks_dir, probe):
    """The failure line of the probe `<task>/<name>`, or None when it raised
    exactly its recorded line."""
    task, name = probe.split("/", 1)
    shown = "{}/{}".format(DISPLAY, task)
    path = os.path.join(tasks_dir, task, "probe_{}.py".format(name))
    with open(os.path.join(tasks_dir, task, "probe_{}.error.txt".format(name)), encoding="utf-8") as f:
        want = f.read().rstrip("\n")
    _, raised = run_file(path, os.path.join(os.getcwd(), "{}__probe_{}".format(task, name)))
    if raised is None:
        return (
            "{}/probe_{}.py: ran to the end, but probe_{}.error.txt says it fails with {}: "
            "if komira does this now, update the page, its catalogue status and the probe"
        ).format(shown, name, name, repr(want))
    got = summary(raised)
    if got == want:
        return None
    sys.stderr.write("--- {}/probe_{}.py raised ---\n{}--- end ---\n".format(
        shown, name, "".join(traceback.format_exception(raised))))
    return "{}/probe_{}.error.txt:1: expected {}, raised {}".format(shown, name, repr(want), repr(got))


# The token kinds that are not code: a call named in a comment is not a call.
NOT_CODE = (tokenize.COMMENT, tokenize.NL, tokenize.NEWLINE, tokenize.INDENT, tokenize.DEDENT, tokenize.ENCODING)


def reaches_sql(method):
    """Whether a method of this name is one of the calls that reach SQL: a
    query, a table registered for SQL to read, or a binding SQL reads."""
    return method in ("sql", "register", "add_sql_binding") or method.startswith("register_")


def check_frames_only(tasks_dir, task):
    """The failure line of the task's example when its code calls a method
    that reaches SQL (the first such call), or None when it calls none."""
    shown = "{}/{}".format(DISPLAY, task)
    with open(os.path.join(tasks_dir, task, "example.py"), "rb") as f:
        try:
            code = [t for t in tokenize.tokenize(f.readline) if t.type not in NOT_CODE]
        except (SyntaxError, tokenize.TokenError) as e:
            return "{}/example.py: cannot be read as Python: {}".format(shown, summary(e))
    for dot, name, paren in zip(code, code[1:], code[2:]):
        if dot.string == "." and name.type == tokenize.NAME and reaches_sql(name.string) and paren.string == "(":
            return "{}/example.py:{}: calls .{}(), and the example runs as frames alone".format(
                shown, name.start[0], name.string)
    return None


def sql_failure(e):
    """The message of a failure of `run_sql.py`: the engine's, `str(e)`, for a
    komira error; `<Type>: <message>` for any other, a fault of the harness."""
    import komira  # the installed wheel, which the SQL mode runs

    return str(e) if isinstance(e, komira.KomiraError) else summary(e)


def run_sql_example(tasks_dir, run_sql, task):
    """The failure line of the SQL task's example, or None when `run_sql.py`
    printed its expected text over `example.sql`."""
    shown = "{}/{}".format(SQL_DISPLAY, task)
    with open(os.path.join(tasks_dir, task, "expected_output.txt"), encoding="utf-8") as f:
        want = f.read()
    got, raised = run_file(run_sql, os.path.join(os.getcwd(), task), os.path.join(tasks_dir, task, "example.sql"))
    if raised is not None:
        sys.stderr.write("--- {}/example.sql failed ---\n{}--- end ---\n".format(
            shown, "".join(traceback.format_exception(raised))))
        return "{}/example.sql: failed: {}".format(shown, sql_failure(raised))
    diff = first_difference(got, want)
    if diff is None:
        return None
    n, a, b = diff
    sys.stderr.write("--- {} expected ---\n{}--- printed ---\n{}--- end ---\n".format(shown, want, got))
    return "{}/expected_output.txt:{}: expected {}, printed {}".format(shown, n, describe(b), describe(a))


def run_sql_probe(tasks_dir, run_sql, probe):
    """The failure line of the SQL probe `<task>/<name>`, or None when it failed
    with exactly its recorded message."""
    task, name = probe.split("/", 1)
    shown = "{}/{}".format(SQL_DISPLAY, task)
    with open(os.path.join(tasks_dir, task, "probe_{}.error.txt".format(name)), encoding="utf-8") as f:
        want = f.read().rstrip("\n")
    _, raised = run_file(
        run_sql,
        os.path.join(os.getcwd(), "{}__probe_{}".format(task, name)),
        os.path.join(tasks_dir, task, "probe_{}.sql".format(name)),
    )
    if raised is None:
        return (
            "{}/probe_{}.sql: ran to the end, but probe_{}.error.txt says it fails with {}: "
            "if komira does this now, update the page, its catalogue status and the probe"
        ).format(shown, name, name, repr(want))
    got = sql_failure(raised)
    if got == want:
        return None
    sys.stderr.write("--- {}/probe_{}.sql failed ---\n{}--- end ---\n".format(
        shown, name, "".join(traceback.format_exception(raised))))
    return "{}/probe_{}.error.txt:1: expected {}, failed with {}".format(shown, name, repr(want), repr(got))


def main(argv):
    opts = parse(argv)
    for lib in opts["host_lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)
    tasks_dir = os.path.abspath(opts["tasks_dir"])
    failures = []
    for kind, value in opts["cases"]:
        if kind == "frames-only":
            f = check_frames_only(tasks_dir, value)
        elif "run_sql" in opts:
            run_sql = os.path.abspath(opts["run_sql"])
            f = run_sql_example(tasks_dir, run_sql, value) if kind == "task" else run_sql_probe(tasks_dir, run_sql, value)
        else:
            f = run_example(tasks_dir, value) if kind == "task" else run_probe(tasks_dir, value)
        if f is not None:
            failures.append(f)
    if failures:
        for f in failures[1:]:
            sys.stderr.write("also failed: {}\n".format(f))
        raise AssertionError(failures[0])


if __name__ == "__main__":
    main(sys.argv[1:])
