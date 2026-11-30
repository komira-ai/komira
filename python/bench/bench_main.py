"""The entry of the benchmark of komira against pandas and polars
(python/bench/README.md): run by wheel_install_run.py in the environment the
pinned wheels were installed into (python/bench/defs.bzl), and by itself for
its child processes.

    bench_main.py [--site <dir>] [--host-lib <lib>]... --lib <dir> <command> <flag>...

`--lib` is the directory that holds the `framebench` package; `--host-lib`
the libraries loaded before anything else (the C++ runtime the wheels'
extension modules need); `--site` is ignored. The commands:

- `part --task <id> --rows <n> --seed <n> --runs <n> --timeout-s <n>
  --run-id <file> --out-json <file> [--libraries <name,...>] [--after
  <file>]`: one part (run.py), in the working directory, written to
  `--out-json`, of the libraries `--libraries` names (every library when it
  is not given), with `--timeout-s` the limit of the whole part. `--after`
  is the part run before it, read only to order the parts one after
  another; it must be a part.
- `merge --sizes <n,n,...> --out-json <file> --part <file>...`: the results
  document of the parts (results.py).
- `child --library <name> --task <id> --data-dir <dir> --runs <n>
  --threads <n> --report <file>`: one library's runs (measure.py), the
  report written to `--report`; on an exception, `{"error": "<Type>:
  <message>"}` is written there and this exits 1.
- `gen --file <name> --rows <n> --seed <n> --out <file> --report <file>`:
  writes one data file (data.py) and its SHA-256 and size to `--report`.

A command line this does not take exits 2 naming the problem.
"""

import ctypes
import json
import os
import sys
import time

_REPEATED = ("--host-lib", "--part")


def parse(argv):
    """(command, {flag: value or [values]}) of `argv`."""
    opts = {k: [] for k in _REPEATED}
    command = None
    i = 0
    while i < len(argv):
        tok = argv[i]
        if not tok.startswith("--"):
            if command is not None:
                usage("two commands, {} and {}".format(command, tok))
            command = tok
            i += 1
            continue
        if i + 1 >= len(argv):
            usage("{} needs a value".format(tok))
        if tok in _REPEATED:
            opts[tok].append(argv[i + 1])
        else:
            opts[tok] = argv[i + 1]
        i += 2
    if command is None:
        usage("no command")
    return command, opts


def usage(msg):
    sys.stderr.write("bench_main: {}\n".format(msg))
    sys.exit(2)


def need(opts, *flags):
    for f in flags:
        if f not in opts:
            usage("{} is required".format(f))
    return [opts[f] for f in flags]


def integer(opts, flag):
    (value,) = need(opts, flag)
    try:
        return int(value)
    except ValueError:
        usage("{} {} is not an integer".format(flag, value))


def write_json(path, doc):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=1, sort_keys=True)
        f.write("\n")


def _part(opts, lib_dir):
    from framebench import machine, run, tasks

    task = tasks.task(need(opts, "--task")[0])
    libraries = tuple(opts["--libraries"].split(",")) if "--libraries" in opts else tasks.LIBRARIES
    for lib in libraries:
        if lib not in tasks.LIBRARIES:
            usage("--libraries names {}; the libraries are {}".format(lib, ", ".join(tasks.LIBRARIES)))
    run_id_file, out = need(opts, "--run-id", "--out-json")
    if "--after" in opts:
        with open(opts["--after"], encoding="utf-8") as f:
            if "task" not in json.load(f):
                usage("--after {} is not a part".format(opts["--after"]))
    with open(run_id_file, encoding="utf-8") as f:
        run_id = f.readline().strip()
    child_argv = [sys.executable, "-I", os.path.abspath(__file__), "--lib", lib_dir]
    for lib in opts["--host-lib"]:
        child_argv += ["--host-lib", lib]
    m = machine.probe()
    options = run.Options(
        seed=integer(opts, "--seed"),
        runs=integer(opts, "--runs"),
        timeout_s=integer(opts, "--timeout-s"),
        workdir=os.getcwd(),
        threads=m["threads"],
        run_id=run_id,
        child_argv=child_argv,
        libraries=libraries,
    )
    write_json(out, run.run_part(task, integer(opts, "--rows"), options, probe=lambda: m))


def _merge(opts, lib_dir):
    from framebench import results

    sizes_text, out = need(opts, "--sizes", "--out-json")
    sizes = [int(s) for s in sizes_text.split(",")]
    parts = []
    for path in opts["--part"]:
        with open(path, encoding="utf-8") as f:
            parts.append(json.load(f))
    write_json(out, results.merge(parts, sizes, results.harness_digest(lib_dir, os.path.abspath(__file__))))


def _child(opts):
    try:
        with open("/proc/self/oom_score_adj", "w", encoding="ascii") as f:
            f.write("1000")
    except OSError:
        pass
    from framebench import measure, tasks

    library, task_id, data_dir, report = need(opts, "--library", "--task", "--data-dir", "--report")
    try:
        doc = measure.measure(
            library,
            tasks.task(task_id),
            data_dir,
            integer(opts, "--runs"),
            integer(opts, "--threads"),
            time.perf_counter_ns,
            measure.ProcMemory(),
        )
    except Exception as e:
        write_json(report, {"error": "{}: {}".format(type(e).__name__, e)})
        raise
    write_json(report, doc)


def _gen(opts):
    from framebench import data

    name, out, report = need(opts, "--file", "--out", "--report")
    data.write(out, name, integer(opts, "--seed"), integer(opts, "--rows"))
    digest, size = data.sha256_file(out)
    write_json(report, {"bytes": size, "sha256": digest})


def main(argv):
    command, opts = parse(argv)
    for lib in opts["--host-lib"]:
        ctypes.CDLL(lib, mode=ctypes.RTLD_GLOBAL)
    (lib_dir,) = need(opts, "--lib")
    lib_dir = os.path.abspath(lib_dir)
    sys.path.insert(0, lib_dir)
    if command == "part":
        _part(opts, lib_dir)
    elif command == "merge":
        _merge(opts, lib_dir)
    elif command == "child":
        _child(opts)
    elif command == "gen":
        _gen(opts)
    else:
        usage("no command {}; the commands are part, merge, child, gen".format(command))


if __name__ == "__main__":
    main(sys.argv[1:])
