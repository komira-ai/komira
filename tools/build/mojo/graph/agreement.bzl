"""Selector agreement (README.md, "Selector agreement"): the sets of tests a landed commit selects.

A test unit is what the graph keys a test by: the welded tests of a library (`<label>[tests]`, its
`[tests][graph]`) and a `mojo_test` (`<label>`, its `[graph]`). For one commit, with the files it changes
and, for each `.mojo` file, whether its public symbols changed (agreement/agreement.zig):

    precise       the units whose `[graph]` key the commit changes, from the key's definition rather than a
                  built key: a source of the unit changed, or a
                  library the unit depends on directly changed a source's public symbols (the key holds
                  the sources and the direct dependencies' public.syms, graph.md);
    conservative  the units whose graph inputs the commit can reach: a source of the unit changed, or any
                  library the unit depends on, directly or not, changed a source;
    selected      the units whose target the affected-target selector (tools/build/ci/affected.bxl) names,
                  or every unit when it widens to the aggregate.

The check holds precise within conservative and conservative within selected, for every commit. Everything
here is pure: the graph comes in as dicts, so the table cases (agreement_cases.bzl) hold it too.
"""

# The kinds of a changed file, as the tool writes them.
KINDS = ["body", "other", "public"]

def parse_changes(lines):
    """(commits, error) from the tool's lines: commits is [(commit, [(kind, path)])] in order, and error
    None; or commits None and error the refusal. Each line is `commit <id>` or `file <kind> <path>`; a
    `file` line before any `commit` line, an unknown kind and any other line are refused, naming the line."""
    out = []
    for i, line in enumerate(lines):
        parts = line.split(" ", 2)
        if parts[0] == "commit" and len(parts) == 2 and parts[1]:
            out.append((parts[1], []))
        elif parts[0] == "file" and len(parts) == 3 and parts[2]:
            if not out:
                return None, "agreement: line {} is a file before any commit: {}".format(i + 1, line)
            if parts[1] not in KINDS:
                return None, "agreement: line {} has the kind {}, not one of {}: {}".format(i + 1, parts[1], ", ".join(KINDS), line)
            out[-1][1].append((parts[1], parts[2]))
        else:
            return None, "agreement: line {} is neither `commit <id>` nor `file <kind> <path>`: {}".format(i + 1, line)
    return out, None

def index_graph(libs, units):
    """The lookups the sets need, from `libs` ({label: struct(srcs, deps)}, the libraries that have a
    `[graph]`) and `units` ({name: struct(target, srcs, deps)}): which libraries and units own each path,
    and which units each library reaches (itself and every library depending on it, directly or not, then
    the units depending on any of them) and reaches directly."""
    lib_of = {}
    for label, lib in libs.items():
        for p in lib.srcs:
            lib_of.setdefault(p, []).append(label)
    unit_of = {}
    for name, u in units.items():
        for p in u.srcs:
            unit_of.setdefault(p, []).append(name)
    dependents = {}
    for label, lib in libs.items():
        for d in lib.deps:
            dependents.setdefault(d, []).append(label)
    direct_units = {}
    for name, u in units.items():
        for d in u.deps:
            direct_units.setdefault(d, []).append(name)

    def reach(label):
        seen = {label: True}
        todo = [label]
        for _ in range(len(libs) + 1):
            if not todo:
                break
            nxt = []
            for l in todo:
                for d in dependents.get(l, []):
                    if d not in seen:
                        seen[d] = True
                        nxt.append(d)
            todo = nxt
        reached = {}
        for l in seen:
            for n in direct_units.get(l, []):
                reached[n] = True
        return reached

    return struct(lib_of = lib_of, unit_of = unit_of, direct_units = direct_units, reach = reach)

def precise_units(graph, files):
    """The units of `precise` for `files` ([(kind, path)])."""
    out = {}
    for kind, path in files:
        for n in graph.unit_of.get(path, []):
            out[n] = True
        if kind == "public":
            for label in graph.lib_of.get(path, []):
                for n in graph.direct_units.get(label, []):
                    out[n] = True
    return out

def conservative_units(graph, files):
    """The units of `conservative` for `files` ([(kind, path)])."""
    out = {}
    for _, path in files:
        for n in graph.unit_of.get(path, []):
            out[n] = True
        for label in graph.lib_of.get(path, []):
            out.update(graph.reach(label))
    return out

def selected_units(units, verdict, labels):
    """The units the selector's answer selects: every unit for `WIDENED`, those whose target is among
    `labels` for `AFFECTED`, and none for any other verdict (`EMPTY`, `VACUOUS`: nothing to build)."""
    if verdict == "WIDENED":
        return {n: True for n in units}
    if verdict != "AFFECTED":
        return {}
    named = {l: True for l in labels}
    return {n: True for n, u in units.items() if u.target in named}

def agreement_problems(commit, precise, conservative, selected, verdict):
    """The lines of a disagreement for one commit, or []: each unit of `precise` outside `conservative`
    and each unit of `conservative` outside `selected`, sorted."""
    out = []
    for n in sorted(precise):
        if n not in conservative:
            out.append("{}: {} is precise (its key changes) but not conservative".format(commit, n))
    for n in sorted(conservative):
        if n not in selected:
            out.append("{}: {} is conservative but the selector ({}) does not select it".format(commit, n, verdict))
    return out

def emptiness_problems(libs, units, conservative_total):
    """The lines saying the real graph came out empty, or []: with no library source, no unit, no unit
    source, or no unit any commit reaches, every set is empty and every commit would agree."""
    out = []
    if not [p for lib in libs.values() for p in lib.srcs]:
        out.append("agreement: no library of the universe has a .mojo source in the repository")
    if not units:
        out.append("agreement: no test unit is in the aggregate")
    elif not [p for u in units.values() for p in u.srcs]:
        out.append("agreement: no test unit has a .mojo source in the repository")
    if conservative_total == 0:
        out.append("agreement: no commit reaches any test unit")
    return out
