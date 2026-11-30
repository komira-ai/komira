"""Holds the public names of an installed package to a docstring.

    check_docstrings.py --package <name> [--out <report>]

The public names of a package are exactly its `__all__`. Each must have a
docstring of its own, and so must each public method and property of a public
class: a name without a leading underscore, defined by the class or by a base
class of the same package, not inherited from `object` or a builtin. A
name whose own text is its value (`__version__`, `AMBIENT`) is held to the
docstring of its type when the type is the package's own, and a dunder name
(`__version__`) is package metadata and is not held to one.

With every name documented, `--out` gets a report line, `<package>: <n> public
names and <m> members, each with a docstring`, and the exit status is 0.
Otherwise it raises `AssertionError` with the one line `<package> has no
docstring on: <qualified names, sorted, ", ">`, and writes nothing.
"""

import argparse
import importlib
import inspect


def _own_doc(attr):
    """The docstring text of `attr` (a class, function, property, static or class method), or None when it has none."""
    doc = getattr(attr, "__doc__", None)
    return doc if doc and doc.strip() else None


def _members(cls, package):
    """The public methods and properties of `cls` that `package` defines, as
    {name: raw attribute}: the class's own and those of its bases from the same
    package, the nearest definition of each name."""
    found = {}
    for base in cls.__mro__:
        if base.__module__.split(".")[0] != package:
            continue
        for name, attr in vars(base).items():
            if name.startswith("_") or name in found:
                continue
            if isinstance(attr, (staticmethod, classmethod, property)) or inspect.isfunction(attr):
                found[name] = attr
    return found


def audit(module):
    """(public names checked, members checked, the qualified names without a
    docstring, sorted) for the package `module`."""
    package = module.__name__
    names = list(module.__all__)
    undocumented = []
    members = 0
    for name in names:
        if name.startswith("__") and name.endswith("__"):
            continue
        obj = getattr(module, name)
        if inspect.isclass(obj):
            if _own_doc(obj) is None:
                undocumented.append(package + "." + name)
            for member, attr in _members(obj, package).items():
                members += 1
                if _own_doc(attr) is None:
                    undocumented.append("{}.{}.{}".format(package, name, member))
        elif inspect.isroutine(obj):
            if _own_doc(obj) is None:
                undocumented.append(package + "." + name)
        elif type(obj).__module__.split(".")[0] != package or not (type(obj).__doc__ or "").strip():
            undocumented.append(package + "." + name)
    return len(names), members, sorted(undocumented)


def main(argv):
    parser = argparse.ArgumentParser(prog="check_docstrings")
    parser.add_argument("--package", required=True)
    parser.add_argument("--out")
    opts = parser.parse_args(argv)
    module = importlib.import_module(opts.package)
    names, members, undocumented = audit(module)
    if undocumented:
        raise AssertionError("{} has no docstring on: {}".format(opts.package, ", ".join(undocumented)))
    if opts.out:
        with open(opts.out, "w", encoding="utf-8") as f:
            f.write("{}: {} public names and {} members, each with a docstring\n".format(opts.package, names, members))


if __name__ == "__main__":
    import sys

    main(sys.argv[1:])
