"""Which linked runs a change needs, and the records `covcheck linked` reads.

The part of linked.bxl that reads no graph (README.md, "The linked census"),
so its cases (tests//functional/coverage_linked:linked_runs_cases) call it with
plain values.

A load is a struct: `label` and `package` (a repository directory) of a library
whose tests load a shared library, and `libs`, a struct per shared library with
its `label`, `package`, `mains` (the repository path of its main source, as a
list) and `owners` ([(import name, package)] of the libraries compiled into it),
and `unattributed` (import names).
"""

def needed_loads(loads, packages):
    """Those of `loads` a change to the repository directories `packages` can
    move a line of: the package is the loader's, a loaded library's, or that of
    a library compiled into one."""
    changed = {p: True for p in packages}
    out = []
    for l in loads:
        reached = [l.package] + [s.package for s in l.libs] + [p for s in l.libs for _, p in s.owners]
        if [p for p in reached if p in changed]:
            out.append(l)
    return out

def owned_packages(loads, packages):
    """The directories of `packages` that own code compiled into a library
    `loads` load, sorted: those whose own tests the census sets beside the linked
    runs."""
    owned = {p: True for l in loads for s in l.libs for _, p in s.owners}
    return sorted({p: True for p in packages if p in owned})

def run_records(loads, linked, own):
    """The records (covcheck/linked.mojo, `parse_linked_runs`) of the runs that
    were built, as lines. `linked` is [(name, report)], the report None for a run
    that failed; `own` is {package: [(name, report)]}. A package with a
    failed run of its own tests has no `own` record: its numbers would count
    lines the failed test runs as lines no test of it does."""
    rows = {}
    for l in loads:
        for s in l.libs:
            rows["library\t" + s.label] = True
            for m in s.mains:
                rows["main\t" + m] = True
            for _, p in s.owners:
                rows["owner\t" + p] = True
            for n in s.unattributed:
                rows["unattributed\t" + n] = True
    lines = sorted(rows)
    for name, report in linked:
        lines.append("failed\t" + name if report == None else "linked\t{}\t{}".format(name, report))
    for package in sorted(own):
        failed = [name for name, report in own[package] if report == None]
        if failed:
            lines += ["failed\t" + name for name in failed]
        else:
            lines += ["own\t{}\t{}".format(name, report) for name, report in own[package]]
    return lines
