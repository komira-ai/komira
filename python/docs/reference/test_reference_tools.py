"""The cases of the reference tools (python/docs/reference), with no Sphinx and no wheel.

- check_docstrings.audit finds, sorted and by qualified name, each public name
  of a package without a docstring: a class, a function, a method, a property,
  a static and a class method, a value of a type of the package that has none,
  and a value of a builtin type; a documented package has none. It counts the
  names and the members checked. A member a class inherits from `object` or a
  builtin is not checked, one it inherits from a class of the same package
  is, once, under the subclass; a private member and a dunder name of
  `__all__` (`__version__`) are not checked.
- check_docstrings.main raises AssertionError with the exact one-line message,
  naming each name, and writes no report; with every name documented it writes
  the report line.
- names.parse reads a version-2 inventory: only the `py` domain, a location
  ending in `$` expanded with the name, sorted, a repeated line once; it
  refuses a file with another header. names.render and names.main write the
  lines `<name>TAB<url>`.
- build_reference.kind tells exceptions, classes, functions (a builtin too)
  and values apart; api_page writes a section per kind that has a name, in name
  order, with dunder names left out and no empty section; index_page names the
  page it lists; clean_warning leaves no build path in a warning; main passes `--out` to the build, or a directory of its own.
"""

import os
import sys
import tempfile
import types
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import build_reference  # noqa: E402
import check_docstrings  # noqa: E402
import names  # noqa: E402

SOURCE = '''
class Base:
    """The base."""

    def inherited(self):
        """Documented in the base."""

    def inherited_gap(self):
        pass


class Shape(Base):
    """A class."""

    def documented(self):
        """Documented."""

    def gap(self):
        pass

    @property
    def prop(self):
        """A property."""
        return 1

    @property
    def prop_gap(self):
        return 1

    @staticmethod
    def static_gap():
        pass

    @classmethod
    def class_gap(cls):
        pass

    def _private(self):
        pass

    flag = True


class Mapping(dict):
    """A dict subclass: `keys` and the rest come from dict."""


class Bare:
    pass


class Fail(Exception):
    """An error."""


class Token:
    """The type of a documented value."""


class Plain:
    pass


def function():
    """A function."""


def function_gap():
    pass


TOKEN = Token()
UNDOC = Plain()
NUMBER = 4
__version__ = "1"
'''


def make(name, all_names, source=SOURCE):
    module = types.ModuleType(name)
    exec(source, module.__dict__)
    module.__all__ = all_names
    return module


def test_audit_names_every_gap_sorted():
    module = make("pkg", ["Bare", "Fail", "Mapping", "NUMBER", "Plain", "Shape", "TOKEN", "UNDOC", "__version__", "function", "function_gap", "len_alias"], SOURCE + "\nlen_alias = len\n")
    checked, members, gaps = check_docstrings.audit(module)
    assert checked == 12
    assert gaps == [
        "pkg.Bare",
        "pkg.NUMBER",
        "pkg.Plain",
        "pkg.Shape.class_gap",
        "pkg.Shape.gap",
        "pkg.Shape.inherited_gap",
        "pkg.Shape.prop_gap",
        "pkg.Shape.static_gap",
        "pkg.UNDOC",
        "pkg.function_gap",
    ], gaps
    # Shape: documented, gap, prop, prop_gap, static_gap, class_gap and the two
    # of Base; Fail, Mapping and Bare define none of their own.
    assert members == 8, members


def test_audit_of_a_documented_package_finds_nothing():
    module = make("good", ["Shape", "Fail", "TOKEN", "function", "__version__"], SOURCE.replace("    def gap(self):\n        pass", '    def gap(self):\n        """Doc."""').replace("def inherited_gap(self):\n        pass", 'def inherited_gap(self):\n        """Doc."""').replace("def prop_gap(self):\n        return 1", 'def prop_gap(self):\n        """Doc."""\n        return 1').replace("def static_gap():\n        pass", 'def static_gap():\n        """Doc."""').replace("def class_gap(cls):\n        pass", 'def class_gap(cls):\n        """Doc."""'))
    assert check_docstrings.audit(module) == (5, 8, [])


def test_whitespace_is_no_docstring():
    module = make("blank", ["f"], 'def f():\n    """   """\n')
    assert check_docstrings.audit(module)[2] == ["blank.f"]


def test_main_refuses_with_one_line_naming_each_name():
    module = make("refused", ["Bare", "function_gap"])
    sys.modules["refused"] = module
    out = os.path.join(tempfile.mkdtemp(), "report.txt")
    try:
        check_docstrings.main(["--package", "refused", "--out", out])
    except AssertionError as e:
        assert str(e) == "refused has no docstring on: refused.Bare, refused.function_gap", str(e)
    else:
        raise AssertionError("main passed a package with gaps")
    assert not os.path.exists(out)


def test_main_writes_the_report_or_nothing():
    module = make("kept", ["Fail", "function"])
    sys.modules["kept"] = module
    out = os.path.join(tempfile.mkdtemp(), "report.txt")
    check_docstrings.main(["--package", "kept", "--out", out])
    with open(out, encoding="utf-8") as f:
        assert f.read() == "kept: 2 public names and 0 members, each with a docstring\n"
    check_docstrings.main(["--package", "kept"])


def inventory(lines, header=names._HEADER):
    return header + b"# Project: x\n# Version: \n# The remainder of this file is compressed using zlib.\n" + zlib.compress("\n".join(lines).encode("utf-8"))


def test_names_reads_the_python_domain_sorted():
    data = inventory(
        [
            "komira.Session py:class 1 api.html#$ -",
            "komira.Session.sql py:method 1 api.html#$ -",
            "api std:doc -1 api.html API reference",
            "komira.abi_version py:function 1 api.html#komira.abi_version abi_version",
            "komira.Session py:class 1 api.html#$ -",
            "not a line",
        ]
    )
    pairs = names.parse(data)
    assert pairs == [
        ("komira.Session", "api.html#komira.Session"),
        ("komira.Session.sql", "api.html#komira.Session.sql"),
        ("komira.abi_version", "api.html#komira.abi_version"),
    ], pairs
    assert names.render(pairs) == "komira.Session\tapi.html#komira.Session\nkomira.Session.sql\tapi.html#komira.Session.sql\nkomira.abi_version\tapi.html#komira.abi_version\n"


def test_names_refuses_another_header():
    try:
        names.parse(inventory(["a py:class 1 x.html#$ -"], header=b"# Sphinx inventory version 1\n"))
    except ValueError as e:
        assert str(e) == "objects.inv is not a Sphinx inventory of version 2"
    else:
        raise AssertionError("parse read a version-1 inventory")


def test_names_main_writes_the_file():
    work = tempfile.mkdtemp()
    with open(os.path.join(work, "objects.inv"), "wb") as f:
        f.write(inventory(["komira.read_csv py:function 1 api.html#$ -"]))
    out = os.path.join(work, "names.tsv")
    names.main(["--html", work, "--out", out])
    with open(out, encoding="utf-8") as f:
        assert f.read() == "komira.read_csv\tapi.html#komira.read_csv\n"


def test_kind():
    module = make("kinds", [])
    assert build_reference.kind(module.Fail) == "exception"
    assert build_reference.kind(module.Shape) == "class"
    assert build_reference.kind(module.function) == "function"
    assert build_reference.kind(len) == "function"
    assert build_reference.kind(module.NUMBER) == "value"


def test_api_page_sections_in_name_order():
    module = make("pkg", ["TOKEN", "function", "Shape", "Fail", "Base", "__version__"])
    assert build_reference.api_page(module) == (
        "pkg API reference\n=================\n"
        "\nClasses\n-------\n"
        "\n.. autoclass:: pkg.Base\n   :members:\n"
        "\n.. autoclass:: pkg.Shape\n   :members:\n"
        "\nExceptions\n----------\n"
        "\n.. autoclass:: pkg.Fail\n   :members:\n"
        "\nFunctions\n---------\n"
        "\n.. autofunction:: pkg.function\n"
        "\nValues\n------\n"
        "\n.. autodata:: pkg.TOKEN\n"
    ), build_reference.api_page(module)
    only = build_reference.api_page(make("one", ["function"]))
    assert "Classes" not in only and "Values" not in only and ".. autofunction:: one.function" in only


def test_index_page():
    assert build_reference.index_page("komira") == "komira reference\n================\n\n.. toctree::\n   :maxdepth: 1\n\n   api\n"


def test_clean_warning_leaves_no_path():
    assert build_reference.clean_warning("/work/site/pkg/__init__.py:docstring of pkg.f:3: WARNING: bad.", "/tmp/x/src") == "docstring of pkg.f:3: WARNING: bad."
    assert build_reference.clean_warning("/tmp/x/src/api.rst:4: WARNING: bad.", "/tmp/x/src") == "<src>/api.rst:4: WARNING: bad."


def test_build_reference_main_passes_the_output_directory():
    calls = []
    real = build_reference.build
    build_reference.build = lambda package, out: calls.append((package, os.path.isdir(out) if out == "given" else out))
    try:
        build_reference.main(["--package", "komira", "--out", "given"])
        build_reference.main(["--package", "komira"])
    finally:
        build_reference.build = real
    assert calls[0] == ("komira", False), calls
    assert calls[1][0] == "komira" and os.path.isabs(calls[1][1]), calls


def main():
    tests = [(n, f) for n, f in globals().items() if n.startswith("test_") and callable(f)]
    for _, f in tests:
        f()
    print("reference_tools: {} tests passed".format(len(tests)))


if __name__ == "__main__":
    main()
