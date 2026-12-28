"""linked_runs_cases: the cases of tools/build/coverage/linked_runs.bzl, at analysis."""

load("@komira//tools/build/coverage:linked_runs.bzl", "needed_loads", "owned_packages", "run_records")

def _lib(name, owners, unattributed = []):
    return struct(
        label = "//{0}:{0}".format(name),
        mains = [name + "/abi.mojo"],
        owners = [(o.rsplit("/", 1)[-1], o) for o in owners],
        package = name,
        unattributed = unattributed,
    )

def _impl(ctx):
    a = struct(label = "//src/a:a", libs = [_lib("so1", ["src/low", "src/top"])], package = "src/a")
    b = struct(label = "//src/b:b", libs = [_lib("so1", ["src/low", "src/top"]), _lib("so2", ["src/far"], ["far_pb"])], package = "src/b")
    loads = [a, b]
    own = {
        "src/far": [("//src/far:far t1", "f1.xml"), ("//src/far:far t2", None)],
        "src/low": [("//src/low:low t1", "l1.xml")],
    }
    cases = {
        # (what was given, what must come back)
        "a change to a compiled-in library reaches every loader of it": (needed_loads(loads, ["src/low"]), [a, b]),
        "a change to a library only one holds reaches that one": (needed_loads(loads, ["src/far"]), [b]),
        "a change to the loader itself reaches it": (needed_loads(loads, ["src/a"]), [a]),
        "a change to the shared library's own package reaches its loaders": (needed_loads(loads, ["so2"]), [b]),
        "a change elsewhere reaches none": (needed_loads(loads, ["docs", "src/lo", "src/low/sub"]), []),
        "no changed package reaches none": (needed_loads(loads, []), []),
        "own tests are those of changed compiled-in packages, once and sorted": (
            owned_packages(loads, ["src/top", "src/a", "src/low", "src/low", "docs"]),
            ["src/low", "src/top"],
        ),
        "no loader owns nothing": (owned_packages([], ["src/low"]), []),
        "records: each library once, a failed run named, a package with a failed own run left out whole": (
            run_records(loads, [("//src/a:a t", "a.xml"), ("//src/b:b t", None)], own),
            [
                "library\t//so1:so1",
                "library\t//so2:so2",
                "main\tso1/abi.mojo",
                "main\tso2/abi.mojo",
                "owner\tsrc/far",
                "owner\tsrc/low",
                "owner\tsrc/top",
                "unattributed\tfar_pb",
                "linked\t//src/a:a t\ta.xml",
                "failed\t//src/b:b t",
                "failed\t//src/far:far t2",
                "own\t//src/low:low t1\tl1.xml",
            ],
        ),
        "records of no load": (run_records([], [], {}), []),
    }
    for name, (got, want) in cases.items():
        if got != want:
            fail("{}: {}: got {}, want {}".format(ctx.label.raw_target(), name, got, want))
    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", ["ok: " + name for name in cases]))]

linked_runs_cases = rule(impl = _impl, attrs = {})
