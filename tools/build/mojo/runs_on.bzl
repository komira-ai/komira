"""Where a program runs: the build setting of mojo_binary (and its
`[shared]`), mojo_shared_lib and mojo_test (README.md, "Where a program runs").

A program says where it runs with two attributes, beside it in BUCK:

    runs_on   "aws-lambda", "cloud-run" or "machine"
    host      "shared" or "owned"; only with runs_on = "machine", and
              required there

`-c mopm.runs_on=<value>` and `-c mopm.host=<value>` override them for one
build. The macros read the two keys when the BUCK file is loaded (a rule
cannot read configuration) and pass them as `mopm_runs_on` and `mopm_host`;
a BUCK file may not set those, except a fixture of the tests cell, where
they stand for the `-c` values.

The rules are mopm's (komira-ai/mopm, spec/build-settings.md; its copy is
spec/build-settings.md here): the attributes are checked first, as mopm
checks `[build]` when it reads `mopm.toml`. Then `-c mopm.runs_on` replaces
both attributes, so `host` then comes from `-c mopm.host` alone, and
`-c mopm.host` alone keeps `runs_on` and replaces only `host`. The merged
setting is checked once. A program built for macOS may not run on
`aws-lambda` or `cloud-run`, which run Linux programs; a test may.

The setting is `-D MOPM_RUNS_ON=<place>`, then, on a machine,
`-D MOPM_HOST=<host>`: written by defines.bzl's define_args after the assert
level and before the target's `defines`, on the compiles of the program
itself, never on a library's `mojo precompile` or a welded test. No setting
writes nothing, so a target that sets neither attribute, built without the
`-c` keys, has the commands and the action keys it had before they existed.

Each refusal is mopm's message with mopm's names for the inputs replaced by
komira's: `--runs-on <v>` by `-c mopm.runs_on=<v>`, `--host <v>` by
`-c mopm.host=<v>`, `[build] runs-on` by the attribute `runs_on`
(`komira_words`). `mopm_build_settings_check` reads every row of the copy of
the table and holds the resolver to it.
"""

load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load(":providers.bzl", "MojoToolchainInfo")

RUNS_ON = ["aws-lambda", "cloud-run", "machine"]
HOSTS = ["shared", "owned"]

# The defines the setting writes, and the attribute that sets each.
SETTING_DEFINES = {
    "MOPM_HOST": "host",
    "MOPM_RUNS_ON": "runs_on",
}

# The place as a person names it, for the macOS refusal.
_PLACE_NAMES = {
    "aws-lambda": "AWS Lambda",
    "cloud-run": "Cloud Run",
}

# What runs in a place that does not own its host, for the refusal of `host`.
_NOT_OWNING = {
    "aws-lambda": "a Lambda function",
    "cloud-run": "a Cloud Run service",
}

_UNKNOWN_PLACE = "is not a place mopm knows; use \"aws-lambda\", \"cloud-run\" or \"machine\""
_UNKNOWN_HOST = "is not a host mopm knows; use \"shared\" or \"owned\""

def _q(text):
    return "\"{}\"".format(text)

def _check_attributes(runs_on, host):
    """The refusal of the attributes alone, or None: mopm's checks of
    `[build]`, in their order."""
    if runs_on == None:
        if host != None:
            return "host is only for runs_on = \"machine\"; this target sets no runs_on (set runs_on = \"machine\")"
        return None
    if runs_on not in RUNS_ON:
        return "runs_on = {} {}".format(_q(runs_on), _UNKNOWN_PLACE)
    if host == None:
        if runs_on == "machine":
            return "runs_on = \"machine\" needs host = \"shared\" or host = \"owned\""
        return None
    if runs_on != "machine":
        return "host is only for runs_on = \"machine\"; {} does not own its host (remove host)".format(_NOT_OWNING[runs_on])
    if host not in HOSTS:
        return "host = {} {}".format(_q(host), _UNKNOWN_HOST)
    return None

def resolve(runs_on, host, cfg_runs_on, cfg_host, os, program):
    """(defines, refusal) of a compile: the `-D` arguments of the setting
    ([] for none) and None, or None and why the setting is refused.

    `runs_on`, `host`: the target's attributes; `cfg_runs_on`, `cfg_host`:
    `-c mopm.runs_on`, `-c mopm.host` (None when not given); `os`: the
    toolchain's (`linux` or `darwin`); `program`: a program or a shared
    library (True), or a test (False).
    """
    refusal = _check_attributes(runs_on, host)
    if refusal != None:
        return None, refusal
    place, chosen, from_cfg = runs_on, host, False
    if cfg_runs_on != None:
        if cfg_runs_on not in RUNS_ON:
            return None, "-c mopm.runs_on={}: {} {}".format(cfg_runs_on, _q(cfg_runs_on), _UNKNOWN_PLACE)
        place, chosen, from_cfg = cfg_runs_on, None, True
    if cfg_host != None:
        if cfg_host not in HOSTS:
            return None, "-c mopm.host={}: {} {}".format(cfg_host, _q(cfg_host), _UNKNOWN_HOST)
        if place == None:
            return None, "-c mopm.host={}: host is only for runs_on = \"machine\"; this build names no place (pass -c mopm.runs_on=machine)".format(cfg_host)
        if place != "machine":
            return None, "-c mopm.host={}: host is only for runs_on = \"machine\"; this build runs on {}".format(cfg_host, _q(place))
        chosen = cfg_host
    if place == None:
        return [], None

    # Only `-c mopm.runs_on=machine` gets here without a host: the
    # attributes refuse `machine` with none.
    if place == "machine" and chosen == None:
        return None, "-c mopm.runs_on=machine: runs_on = \"machine\" needs -c mopm.host=shared or -c mopm.host=owned"
    if program and os == "darwin" and place != "machine":
        where = "-c mopm.runs_on={}".format(place) if from_cfg else "runs_on = {}".format(_q(place))
        return None, "{}: {} runs Linux programs; build this on Linux (linux-64 or linux-aarch64)".format(where, _PLACE_NAMES[place])
    args = ["-D", "MOPM_RUNS_ON=" + place]
    if chosen != None:
        args += ["-D", "MOPM_HOST=" + chosen]
    return args, None

def setting_args(ctx, program):
    """The `-D` arguments of the setting of `ctx`'s target (a mojo_binary,
    mojo_test or mojo_shared_lib); fails analysis, naming the target, when
    the setting is refused."""
    os = ctx.attrs.toolchain[MojoToolchainInfo].os
    args, refusal = resolve(ctx.attrs.runs_on, ctx.attrs.host, ctx.attrs.mopm_runs_on, ctx.attrs.mopm_host, os, program)
    if refusal != None:
        fail("{}: {}".format(ctx.label.raw_target(), refusal))
    return args

RUNS_ON_ATTRS = {
    "host": attrs.option(attrs.string(), default = None),
    # `-c mopm.host` and `-c mopm.runs_on`, set by the macro (with_setting_config).
    "mopm_host": attrs.option(attrs.string(), default = None),
    "mopm_runs_on": attrs.option(attrs.string(), default = None),
    "runs_on": attrs.option(attrs.string(), default = None),
}

def with_setting_config(rule):
    """`rule`, given `mopm_runs_on` and `mopm_host` from `-c mopm.runs_on`
    and `-c mopm.host` (nothing when a key is not given)."""
    def call(**kwargs):
        for attr, key in (("mopm_host", "host"), ("mopm_runs_on", "runs_on")):
            if attr in kwargs:
                if get_cell_name() != "tests":
                    fail("{}: `{}` is -c mopm.{} of the build; a BUCK file sets `{}`".format(kwargs.get("name", "?"), attr, key, key))
                continue
            value = read_root_config("mopm", key, None)
            if value != None:
                kwargs[attr] = value
        rule(**kwargs)
    return call

# ---- What the compiles put on their command lines ---------------------------

MojoDefinesInfo = provider(fields = {
    # {action category: the distinct `-D` texts of the target's compiles of
    # that category, each the arguments joined by spaces ("" for none), in the
    # order they were first used}
    "defines": provider_field(dict[str, list[str]]),
})

def _defines_check_impl(ctx):
    if not ctx.attrs.rows:
        fail("{}: rows is empty: a check of no compile checks nothing".format(ctx.label.raw_target()))
    bad = []
    lines = []
    for dep, category, want in ctx.attrs.rows:
        name = str(dep.label.raw_target())
        got = dep[MojoDefinesInfo].defines.get(category, [])
        if not got:
            bad.append("{} has no {} compile".format(name, category))
        elif got != [want]:
            bad.append("{} {}: {}, expected {}".format(name, category, " | ".join([repr(g) for g in got]), repr(want)))
        else:
            lines.append("{}\t{}\t{}".format(name, category, want))
    if bad:
        fail("{}: defines: {}".format(ctx.label.raw_target(), "; ".join(bad)))
    return [DefaultInfo(default_output = ctx.actions.write("defines.tsv", lines))]

_defines_check = rule(
    impl = _defines_check_impl,
    doc = "Fails analysis unless every compile of each row's target and action category puts exactly the row's `-D` text on its command line (MojoDefinesInfo).",
    attrs = {
        # (target, action category, the `-D` arguments joined by spaces, "" for none)
        "rows": attrs.list(attrs.tuple(attrs.dep(providers = [MojoDefinesInfo]), attrs.string(), attrs.string())),
    },
)

mojo_defines_check = declares_docs(_defines_check)

# ---- The table of mopm's spec/build-settings.md ------------------------------

_COMMANDS = ["build", "build <file.mojo>", "run", "test"]
_OSES = {"linux": "linux", "macos": "darwin"}

def komira_words(message):
    """mopm's refusal `message` with komira's names for the inputs: a
    `mopm.toml` location and `[build] ` dropped, `--runs-on <v>` written
    `-c mopm.runs_on=<v>`, `--host <v>` written `-c mopm.host=<v>`, and
    `runs-on` written `runs_on`."""
    if message.startswith("mopm.toml"):
        at = message.find(": [build] ")
        if at >= 0:
            message = message[at + len(": [build] "):]
    return message.replace("--runs-on ", "-c mopm.runs_on=").replace("--host ", "-c mopm.host=").replace("runs-on", "runs_on")

def cell_path(label, artifact):
    """`artifact`'s path in its cell: `short_path`, with the package of
    `label` before it when it does not start with it already."""
    p = artifact.short_path
    if not label.package or p.startswith(label.package + "/"):
        return p
    return label.package + "/" + p

def _cell(text):
    """A cell without its spaces and its one pair of backticks."""
    s = text.strip(" ")
    if len(s) >= 2 and s.startswith("`") and s.endswith("`"):
        return s[1:-1]
    return s

def _unquoted(text):
    """A `[build]` cell's value: the TOML string without its quotes; None
    for an empty cell."""
    if not text:
        return None
    if len(text) >= 2 and text.startswith("\"") and text.endswith("\""):
        return text[1:-1]
    return text

def _result_words(result):
    """A result cell as the rules write it: `none`, the defines in
    backticks, or `refused: ` and the message in komira's words."""
    if result.startswith("refused: "):
        return "refused: `{}`".format(komira_words(_cell(result[len("refused: "):])))
    return result

def _kind(result):
    if result == "none":
        return "none"
    return "refused" if result.startswith("refused:") else "defines"

def table_findings(path, text):
    """What is wrong with the table of the build settings spec `text` (at
    `path`) against the resolver: one line per fault, in the order of the
    file, then one per command, system and kind of result no row has."""
    findings = []
    seen = {}
    in_table = False
    n = 0
    tables = 0
    for line in text.split("\n"):
        n += 1
        if line.startswith("| command |"):
            in_table = True
            tables += 1
            continue
        if not in_table:
            continue
        if not line.startswith("|"):
            in_table = False
            continue
        if line.startswith("|---"):
            continue
        cells = line.split("|")[1:-1]
        if len(cells) != 7:
            findings.append("{}:{}: {} cells, not 7".format(path, n, len(cells)))
            continue
        command, os = _cell(cells[0]), _cell(cells[1])
        m_runs_on, m_host = _unquoted(_cell(cells[2])), _unquoted(_cell(cells[3]))
        f_runs_on, f_host = _cell(cells[4]) or None, _cell(cells[5]) or None
        result = cells[6].strip(" ")
        if command not in _COMMANDS:
            findings.append("{}:{}: command `{}` is not build, `build <file.mojo>`, run or test".format(path, n, command))
            continue
        if os not in _OSES:
            findings.append("{}:{}: os `{}` is not linux or macos".format(path, n, os))
            continue
        if command in ("build <file.mojo>", "run") and (m_runs_on != None or m_host != None):
            findings.append("{}:{}: `{}` reads no [build], but the row names one".format(path, n, command))
            continue
        args, refusal = resolve(m_runs_on, m_host, f_runs_on, f_host, _OSES[os], command != "test")
        if refusal != None:
            got = "refused: `{}`".format(refusal)
        elif not args:
            got = "none"
        else:
            got = "`{}`".format(" ".join(args))
        want = _result_words(result)
        if want != got:
            findings.append("{}:{}: the table's result, in the rules' words, is {}; the rules give {}".format(path, n, want, got))
        seen[command] = True
        seen[os] = True
        seen[_kind(result)] = True
    if not tables:
        findings.append("{}: no table with a `| command |` header".format(path))
    for k in _COMMANDS + ["linux", "macos", "none", "defines", "refused"]:
        if k not in seen:
            findings.append("{}: no row with `{}`".format(path, k))
    return findings

def _table_impl(actions, spec, path, label, expect, out):
    got = table_findings(path, spec.read_string())
    if got == expect:
        status = "success"
        message = "{}: {}".format(label, "every row holds" if not expect else "the table is refused with the {} findings expected".format(len(expect)))
    else:
        status = "failure"
        message = "{}: the build settings table check gave\n  {}\nexpected\n  {}".format(label, "\n  ".join(got) or "(nothing)", "\n  ".join(expect) or "(nothing)")
    actions.write_json(out, {"data": {"message": message, "status": status}, "version": 1})
    return []

_table = dynamic_actions(
    impl = _table_impl,
    attrs = {
        "expect": dynattrs.value(list[str]),
        "label": dynattrs.value(str),
        "out": dynattrs.output(),
        "path": dynattrs.value(str),
        "spec": dynattrs.artifact_value(),
    },
)

def _table_check_impl(ctx):
    out = ctx.actions.declare_output("build_settings_table/{}.json".format(ctx.label.name))
    ctx.actions.dynamic_output_new(_table(
        expect = ctx.attrs.expect,
        label = str(ctx.label.raw_target()),
        out = out.as_output(),
        path = ctx.attrs.spec.short_path,
        spec = ctx.attrs.spec,
    ))
    return [
        DefaultInfo(default_output = out),
        ValidationInfo(validations = [ValidationSpec(name = "build_settings_table", validation_result = out)]),
    ]

_table_check = rule(
    impl = _table_check_impl,
    doc = "Reads the table of a build settings spec (mopm's spec/build-settings.md) and runs the resolver of runs_on.bzl on every row. Its validation fails unless the findings are exactly `expect` (none for a table that holds).",
    attrs = {
        "expect": attrs.list(attrs.string(), default = [], doc = "The findings, in order; empty for a table every row of which holds."),
        "spec": attrs.source(doc = "The Markdown file holding the table."),
    },
)

mopm_build_settings_check = declares_docs(_table_check)
