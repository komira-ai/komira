"""Builds the HTML reference of an installed package with Sphinx autodoc.

    build_reference.py --package <name> [--out <directory>]

The public names of the package are exactly its `__all__`, and the reference
documents exactly those: `index.html` and one page, `api.html`, whose sections
are the package's classes (each with its public members), exceptions,
functions and values, each by the autodoc directive of its kind, in name order.
The pages (`index.rst`, `api.rst`) are written from `__all__` into a new
temporary directory with `conf.py` beside this script, and Sphinx runs on it
as `sphinx-build -b html -W --keep-going -E -q`: no network, no cache, and any
warning (a docstring Sphinx cannot read, a name it cannot import) fails the
build. The failure is an `AssertionError` whose one line is `Sphinx refused
the reference of <name>: ` and the warnings (`clean_warning`: the temporary
directory written `<src>`, the file a docstring is in left out), joined by ` | `. Without `--out` the HTML goes to
a temporary directory that is removed.
"""

import argparse
import importlib
import inspect
import os
import re
import shutil
import tempfile

_SECTIONS = (
    ("Classes", "class", ".. autoclass:: {}\n   :members:\n"),
    ("Exceptions", "exception", ".. autoclass:: {}\n   :members:\n"),
    ("Functions", "function", ".. autofunction:: {}\n"),
    ("Values", "value", ".. autodata:: {}\n"),
)


def kind(obj):
    """`exception`, `class`, `function` or `value`: how the reference documents `obj`."""
    if inspect.isclass(obj):
        return "exception" if issubclass(obj, BaseException) else "class"
    if inspect.isroutine(obj):
        return "function"
    return "value"


def api_page(module):
    """The text of api.rst for the package `module`: a section per kind that has
    a name, the names of each in sorted order, dunder metadata (`__version__`) left to the
    package's own docstring."""
    package = module.__name__
    groups = {}
    for name in module.__all__:
        if name.startswith("__") and name.endswith("__"):
            continue
        groups.setdefault(kind(getattr(module, name)), []).append(name)
    title = package + " API reference"
    parts = [title + "\n" + "=" * len(title) + "\n"]
    for heading, key, directive in _SECTIONS:
        if key not in groups:
            continue
        parts.append(heading + "\n" + "-" * len(heading) + "\n")
        for name in sorted(groups[key]):
            parts.append(directive.format(package + "." + name))
    return "\n".join(parts)


def index_page(package):
    """The text of index.rst: the page's title and the table of contents."""
    title = package + " reference"
    return "{}\n{}\n\n.. toctree::\n   :maxdepth: 1\n\n   api\n".format(title, "=" * len(title))


def clean_warning(line, src):
    """The warning `line` with the place it names written the same on every build: the
    source directory `src` is `<src>`, and the file a docstring was read from is left
    out (`docstring of komira.f:3: WARNING: ...`)."""
    return re.sub(r"^.*?:docstring of ", "docstring of ", line.replace(src, "<src>"))


def build(package, out):
    """Runs Sphinx over the reference of `package` into `out`; raises
    AssertionError with the warnings if it gives any."""
    from sphinx.cmd.build import build_main

    module = importlib.import_module(package)
    with tempfile.TemporaryDirectory() as work:
        src = os.path.join(work, "src")
        os.mkdir(src)
        shutil.copyfile(os.path.join(os.path.dirname(os.path.abspath(__file__)), "conf.py"), os.path.join(src, "conf.py"))
        with open(os.path.join(src, "index.rst"), "w", encoding="utf-8") as f:
            f.write(index_page(package))
        with open(os.path.join(src, "api.rst"), "w", encoding="utf-8") as f:
            f.write(api_page(module))
        warnings = os.path.join(work, "warnings.txt")
        status = build_main(["-b", "html", "-W", "--keep-going", "-E", "-q", "-d", os.path.join(work, "doctrees"), "-w", warnings, src, out])
        if status != 0:
            with open(warnings, encoding="utf-8") as f:
                lines = [clean_warning(line, src) for line in f.read().splitlines() if line.strip()]
            raise AssertionError("Sphinx refused the reference of {}: {}".format(package, " | ".join(lines)))


def main(argv):
    parser = argparse.ArgumentParser(prog="build_reference")
    parser.add_argument("--package", required=True)
    parser.add_argument("--out")
    opts = parser.parse_args(argv)
    if opts.out:
        build(opts.package, opts.out)
        return
    with tempfile.TemporaryDirectory() as out:
        build(opts.package, out)


if __name__ == "__main__":
    import sys

    main(sys.argv[1:])
