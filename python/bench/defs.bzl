"""The benchmark of komira against pandas and polars (python/bench/README.md):
the fixed list of tasks and row counts, and the rules that run it on the
build farm.

`KOMIRA_WHEEL` is the published komira wheel, `PINS` the pins of the rest
of the environment (pandas, polars and their closure), and `WHEEL_FILES` the
labels of all of them (python/bench/BUCK downloads them).

`TASKS`, `LIBRARIES`, `SIZES`, `SEED`, `RUNS` and `TIMEOUT_S` are the run:
the tasks and libraries of python/bench/framebench/tasks.py, in its order
(the unit test holds the lists equal), at each row count, from the one seed,
with `RUNS` warm runs after the cold one and `TIMEOUT_S` seconds for a whole
part.

`framebench_action(name, args, wheels, python, lib, files, parts)` is one
build action: `wheels` installed into an empty virtual environment of the
interpreter `python`, as `wheel_install_test` installs them
(python/install_test.bzl, the same driver; with `--skip-requirements`, since
the wheels are the whole closure), then python/bench/bench_main.py run there
from an empty directory with `args`, `--lib <lib>`, `<flag> <path>` for each
of `files` and `--part <path>` for each of `parts`, and `--out-json <the
output>`. The output, `<name>.json`, is the file the script wrote; the
working directory, and the data written there, is deleted when the script
passes.

`framebench(name, wheels, python, lib, run_id)` declares the whole run:
`<task>_<size>_<library>` for each size of `SIZES`, task of `TASKS` and
library of `LIBRARIES` (in that order), each a `part` action of that one
library that takes the part before it as `--after`, so the farm runs them
one after another and no two parts share a machine's time;
and `name`, the `merge` of every part: the results document. `run_id` is a
source file whose first line names the run: it is an input of every part,
so changing it runs them all again, and it is written into the results.
"""

load("@komira//third_party/python:pins.bzl", "WHEELS")
load("@komira//tools/build/lint:doc_tree.bzl", "declares_docs")
load("@komira//tools/build/platforms:defs.bzl", "LINUX_X86_64")
load("@komira//tools/build/python:defs.bzl", "PythonDistInfo")

# The published komira wheel the benchmark measures, as PyPI serves it.
KOMIRA_WHEEL = {
    "file": "komira-0.1.1705-py3-none-manylinux_2_35_x86_64.whl",
    "sha256": "cca463e46c0d030fa8cd56b36f30abe1f82c9d28c839407ec35ea3ffa0cc32e6",
    "size": 13533436,
    "url": "https://files.pythonhosted.org/packages/7e/f9/d2555c00c7d1bd0c75c02b2f036999d756cfe7148f157a0ad107934e6836/komira-0.1.1705-py3-none-manylinux_2_35_x86_64.whl",
}

# pandas, polars and their closure, and komira's pyarrow and protobuf: the
# pins of third_party/python/pins.bzl for CPython 3.13 on linux x86_64.
_CLOSURE = [
    "numpy",
    "pandas",
    "polars",
    "polars-runtime-32",
    "protobuf",
    "pyarrow",
    "python-dateutil",
    "six",
    "tzdata",
]

PINS = [w for w in WHEELS if w["name"] in _CLOSURE]

# Every wheel the benchmark's environment holds, as python/bench/BUCK
# downloads them.
WHEEL_FILES = ["komira//python/bench:" + w["file"] for w in [KOMIRA_WHEEL] + PINS]

TASKS = [
    "groupby_sum",
    "filter_project",
    "join",
    "read_csv",
    "read_parquet",
    "sort",
    "topn_per_group",
]

SIZES = {
    "1m": 1000000,
    "10m": 10000000,
    "100m": 100000000,
}

LIBRARIES = [
    "pandas",
    "polars",
    "komira",
]

SEED = 7

RUNS = 5

# The limit of one part: writing the data and one library's runs. The farm's
# executor stops an action at 3600 s when the action names no timeout of its
# own, and a build action names none; a part ends within this limit
# (python/bench/framebench/run.py), so the executor never stops one and the
# parts after it still run.
TIMEOUT_S = 3300

def _framebench_action_impl(ctx):
    dist = ctx.attrs.python[PythonDistInfo]
    out = ctx.actions.declare_output(ctx.label.name + ".json")
    passed = ctx.actions.declare_output(ctx.label.name + ".pass")
    tmp = ctx.actions.declare_output(ctx.label.name + ".tmp", dir = True)
    cmd = cmd_args(
        cmd_args(dist.root, format = "{}/" + dist.exe),
        "-I",
        "-S",
        ctx.attrs._driver,
        "--installer",
        ctx.attrs._installer,
        "--out",
        passed.as_output(),
        "--tmpdir",
        tmp.as_output(),
        "--skip-requirements",
    )
    for w in ctx.attrs.wheels:
        cmd.add("--wheel", w)
    for lib in dist.preload:
        cmd.add("--host-lib", cmd_args(dist.native_libs, format = "{}/" + lib))
    for a in ctx.attrs.args:
        cmd.add("--arg", a)
    cmd.add("--path-arg", cmd_args(ctx.attrs.lib, format = "--lib={}"))
    for flag, f in sorted(ctx.attrs.files.items()):
        if not flag.startswith("--") or "{" in flag or "}" in flag:
            fail("{}: files key {} is not a flag".format(ctx.label, flag))
        cmd.add("--path-arg", cmd_args(f, format = flag + "={}"))
    for p in ctx.attrs.parts:
        cmd.add("--path-arg", cmd_args(p[DefaultInfo].default_outputs[0], format = "--part={}"))
    cmd.add("--path-arg", cmd_args(out.as_output(), format = "--out-json={}"))
    cmd.add("--script", ctx.attrs.script)
    ctx.actions.run(cmd, env = {"LC_ALL": "C", "TZ": "UTC0"}, category = "framebench")
    return [DefaultInfo(default_output = out, other_outputs = [passed, tmp])]

_framebench_action = rule(
    impl = _framebench_action_impl,
    doc = "Runs python/bench/bench_main.py with `args` in an empty virtual environment of `python` holding `wheels` (python/bench/defs.bzl); the output is the JSON file it writes.",
    attrs = {
        "args": attrs.list(attrs.string()),
        "files": attrs.dict(attrs.string(), attrs.source(), default = {}),
        "lib": attrs.source(),
        "parts": attrs.list(attrs.dep(), default = []),
        "python": attrs.exec_dep(providers = [PythonDistInfo]),
        "script": attrs.source(default = "komira//python/bench:bench_main.py"),
        "wheels": attrs.list(attrs.source()),
        "_driver": attrs.source(default = "komira//python/tests:wheel_install_run.py"),
        "_installer": attrs.source(default = "komira//tools/build/python:wheel_install.py"),
    },
)

def _framebench_action_macro(**kwargs):
    kwargs.setdefault("exec_compatible_with", LINUX_X86_64)
    kwargs.setdefault("target_compatible_with", LINUX_X86_64)  # komira-limit:manylinux-wheel-linux-x86-64
    _framebench_action(**kwargs)

framebench_action = declares_docs(_framebench_action_macro)

def _framebench_macro(name, wheels, python, lib, run_id, visibility = None):
    parts = []
    after = None
    for size, rows in SIZES.items():
        for task in TASKS:
            for library in LIBRARIES:
                part = "{}_{}_{}".format(task, size, library)
                files = {"--run-id": run_id}
                if after:
                    files["--after"] = after
                _framebench_action_macro(
                    name = part,
                    args = [
                        "part",
                        "--task",
                        task,
                        "--libraries",
                        library,
                        "--rows",
                        str(rows),
                        "--seed",
                        str(SEED),
                        "--runs",
                        str(RUNS),
                        "--timeout-s",
                        str(TIMEOUT_S),
                    ],
                    wheels = wheels,
                    python = python,
                    lib = lib,
                    files = files,
                )
                after = ":" + part
                parts.append(":" + part)
    _framebench_action_macro(
        name = name,
        args = ["merge", "--sizes", ",".join([str(r) for r in SIZES.values()])],
        wheels = wheels,
        python = python,
        lib = lib,
        parts = parts,
        visibility = visibility,
    )

framebench = declares_docs(_framebench_macro)
