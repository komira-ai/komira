"""Only an entry reads the build setting: the source check of mojo_library
(README.md, "Where a program runs").

A library's `.mojoc` is the same for every build setting only if no library
source reads `MOPM_RUNS_ON` or `MOPM_HOST` (runs_on.bzl), so a mojo_library
whose `srcs` name either is refused, unless it is an entry library:
`entry = True`, a package whose job is to turn the setting into a runtime
and a request entry. In an entry library a line at the left margin that names
one (a module-level `comptime`) is refused too: the setting is read inside
the function body that uses it. The check is mopm's (komira-ai/mopm,
src/core/setting_reads.zig), with mopm's messages but the fix said in
komira's words:

    <target>: <path>:<line>: a library reads MOPM_RUNS_ON; only an entry reads the build setting. Make this code generic over [RT: Runtime], or, if this package is an entry library, set entry = True on its mojo_library
    <target>: <path>:<line>: an entry library reads MOPM_HOST outside a function body; read the build setting inside the function that uses it

It is a text search, line by line, of the `.mojo` files of `srcs` (not
`test_srcs`), in the order
of their paths, naming the first line refused. A define is named when its
name stands alone, not inside a longer identifier (`MOPM_HOSTNAME` is not
`MOPM_HOST`). A line whose first character other than a space or a tab is `#`
is a comment and reads nothing. Being a text search, it reads no syntax: a
string or a docstring line naming a define counts as a read, and so, in an
entry library, does a line at the left margin whose trailing comment names
one. Nothing is compiled.

Analysis cannot read a source, so the check is the library's validation
`setting_reads`: a dynamic action reads the sources and writes its verdict,
and every build holding the library fails when it is refused. Its result is
not an input of any compile, so no action key moves.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load(":runs_on.bzl", "SETTING_DEFINES", "cell_path")

ENTRY_ATTRS = {
    # True for an entry library, which may read the build setting in a
    # function body; see setting_reads.bzl.
    "entry": attrs.bool(default = False),
}

def _ident_char(c):
    return c.isalnum() or c == "_"

def _first_define(line):
    """The define named first on `line` (standing alone), or None."""
    best, best_at = None, len(line)
    for d in sorted(SETTING_DEFINES.keys()):
        start = 0
        for _ in range(len(line)):
            at = line.find(d, start)
            if at < 0:
                break
            end = at + len(d)
            alone = (at == 0 or not _ident_char(line[at - 1])) and (end == len(line) or not _ident_char(line[end]))
            if alone:
                if at < best_at:
                    best, best_at = d, at
                break
            start = at + 1
    return best

def first_refused(text, entry):
    """(line number, define, module level) of the first line of the source
    `text` that is refused, or None. In an entry library (`entry`) only a
    line at the left margin is refused."""
    n = 0
    for line in text.split("\n"):
        n += 1
        body = line.lstrip(" \t")
        if not body or body.startswith("#"):
            continue
        d = _first_define(line)
        if d == None:
            continue
        if not entry:
            return (n, d, False)
        if len(body) == len(line):
            return (n, d, True)
    return None

def refusal_message(path, read):
    """The refusal of `read` (first_refused's answer) in the source `path`."""
    line, define, module_level = read
    if module_level:
        return "{}:{}: an entry library reads {} outside a function body; read the build setting inside the function that uses it".format(path, line, define)
    return "{}:{}: a library reads {}; only an entry reads the build setting. Make this code generic over [RT: Runtime], or, if this package is an entry library, set entry = True on its mojo_library".format(path, line, define)

def _verdict(label, sources, entry):
    """The refusal of the first source refused, as `<label>: <message>`, or
    None. `sources`: (path, text) pairs."""
    for path, text in sorted(sources):
        read = first_refused(text, entry)
        if read != None:
            return "{}: {}".format(label, refusal_message(path, read))
    return None

def _write(actions, out, failed, message):
    actions.write_json(out, {"data": {"message": message, "status": "failure" if failed else "success"}, "version": 1})

def _check_impl(actions, srcs, paths, label, entry, out):
    refused = _verdict(label, zip(paths, [s.read_string() for s in srcs]), entry)
    if refused != None:
        _write(actions, out, True, refused)
    else:
        _write(actions, out, False, "{}: no source reads the build setting{}".format(label, " outside a function body" if entry else ""))
    return []

_check = dynamic_actions(
    impl = _check_impl,
    attrs = {
        "entry": dynattrs.value(bool),
        "label": dynattrs.value(str),
        "out": dynattrs.output(),
        "paths": dynattrs.value(list[str]),
        "srcs": dynattrs.list(dynattrs.artifact_value()),
    },
)

def _declare_check(ctx, name, srcs, entry):
    srcs = [s for s in srcs if s.basename.endswith(".mojo")]
    out = ctx.actions.declare_output(name)
    ctx.actions.dynamic_output_new(_check(
        entry = entry,
        label = str(ctx.label.raw_target()),
        out = out.as_output(),
        paths = [cell_path(ctx.label, s) for s in srcs],
        srcs = srcs,
    ))
    return out

def setting_reads(ctx):
    """The `setting_reads` ValidationSpec of a mojo_library (`srcs`,
    `entry`)."""
    out = _declare_check(ctx, "setting_reads.json", ctx.attrs.srcs, ctx.attrs.entry)
    return ValidationSpec(name = "setting_reads", validation_result = out)

# ---- The check's own cases ----------------------------------------------------
# A `setting_reads_case` runs the check above, unchanged, on its `srcs` and
# `entry` as a mojo_library with them would, and passes only when the check
# answers as the case says: refused with exactly `expect`, or passed when
# `expect` is empty. A refusal is the case's green, and a check that stops
# refusing is its red (tests//negative/runs_on).

def _case_impl(actions, result, expect, out):
    data = result.read_json()["data"]
    if not expect:
        wrong = None if data["status"] == "success" else "the check refused a case it must pass: {}".format(data["message"])
    elif data["status"] != "failure":
        wrong = "the check passed a case it must refuse with `{}`: {}".format(expect, data["message"])
    elif data["message"] != expect:
        wrong = "the check refused with `{}`, not `{}`".format(data["message"], expect)
    else:
        wrong = None
    _write(actions, out, wrong != None, wrong or "the check answered as the case expects")
    return []

_case = dynamic_actions(
    impl = _case_impl,
    attrs = {
        "expect": dynattrs.value(str),
        "out": dynattrs.output(),
        "result": dynattrs.artifact_value(),
    },
)

def _case_rule_impl(ctx):
    result = _declare_check(ctx, "setting_reads.json", ctx.attrs.srcs, ctx.attrs.entry)
    out = ctx.actions.declare_output("setting_reads_case/{}.json".format(ctx.label.name))
    ctx.actions.dynamic_output_new(_case(expect = ctx.attrs.expect, out = out.as_output(), result = result))
    return [
        DefaultInfo(default_output = out),
        ValidationInfo(validations = [ValidationSpec(name = "setting_reads_case", validation_result = out)]),
    ]

_case_rule = rule(
    impl = _case_rule_impl,
    doc = "A case of mojo_library's build setting source check: green only when the check refuses `srcs` with exactly `expect`, or passes them when `expect` is empty.",
    attrs = {
        "expect": attrs.string(doc = "The whole refusal, `<this target>: <path>:<line>: ...`; empty when the check must pass."),
        "srcs": attrs.list(attrs.source(), doc = "The library sources the check reads."),
    } | ENTRY_ATTRS,
)

setting_reads_case = declares_docs(_case_rule)

def _wired_impl(ctx):
    for lib in ctx.attrs.libraries:
        v = lib.get(ValidationInfo)
        names = [s.name for s in v.validations] if v else []
        if "setting_reads" not in names:
            fail("{}: {} returns no `setting_reads` validation (validations: {}), so no build reads its sources for the build setting (tools/build/mojo/setting_reads.bzl)".format(ctx.label.raw_target(), lib.label.raw_target(), names))
    return [DefaultInfo()]

_wired = rule(
    impl = _wired_impl,
    doc = "Fails analysis unless each of `libraries` returns a `ValidationInfo` holding the `setting_reads` validation.",
    attrs = {"libraries": attrs.list(attrs.dep(), doc = "mojo_library targets.")},
)

setting_reads_wired = declares_docs(_wired)
