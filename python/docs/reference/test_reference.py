"""The API reference's builder (reference.py), on the fixture packages of
fixtures/, with the pinned Sphinx installed (BUCK, `reference_test`):

- the command line: an unknown flag, a flag with no value or given twice, no
  `--module`, and `--tasks-dir` without `--catalogue` are refused by name;
- the public names are exactly `__all__`: a module with none, or whose
  `__all__` names what it does not have, is refused;
- the members of a public class are its public methods, properties and class
  attributes that the package defines, its private base's included and
  `dict`'s and `Exception`'s left out;
- the docstring check passes a package whose every public name has its own
  docstring, and names every one that has none: a function, a class with
  none of its own, a method that overrides a documented one, a property, a
  class attribute and a constant with no `#:` comment, an inherited member at
  each class that shows it;
- the examples an object is linked to: a name the code names through each
  kind of import, a method called where exactly one class has it, never one
  of two classes, never a name of another library or a method of a class
  outside the package (`dict.keys`), never the module itself (a call
  `.<method>(` on another library's object whose name exactly one public
  class has is linked: the rule cannot tell them apart);
  task directories in rank order, a directory no catalogue entry has or with
  another rank refused;
- the reST: a question's markup escaped, the examples' rubric, a module's page
  and the first page, byte for byte;
- the build: the pages, `names.tsv` line for line, the examples linked from
  the object's entry, no `.buildinfo` or `objects.inv`, the same bytes on a
  second build; `str` in a signature links neither of two `.str` properties
  and warns of nothing; a docstring Sphinx cannot read fails it with the
  warnings;
- the run: the check alone writes nothing and fails with the line that names
  every undocumented name; the command exits 1 with `reference: <reason>`
  as its one line, and returns when the check passes;
- a property with no getter has no docstring.

    python3 -I test_reference.py --site <dir> [--host-lib <lib>]...
        --reference <reference.py> --fixtures <dir holding fixtures/>
"""

import contextlib
import importlib
import importlib.util
import io
import json
import os
import sys


def _opts(argv):
    out = {}
    i = 0
    while i < len(argv):
        out.setdefault(argv[i], []).append(argv[i + 1])
        i += 2
    return out


OPTS = _opts(sys.argv[1:])
_spec = importlib.util.spec_from_file_location("reference", OPTS["--reference"][0])
ref = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ref)
sys.path.insert(0, OPTS["--fixtures"][0])

documented = importlib.import_module("fixtures.documented")
undocumented = importlib.import_module("fixtures.undocumented")
DOC = "fixtures.documented"


def refused(fn, *args):
    """The message of the Refused that `fn(*args)` raises."""
    try:
        fn(*args)
    except ref.Refused as e:
        return str(e)
    raise AssertionError("{} did not refuse".format(fn.__name__))


def tree(path):
    """{relative path: bytes} of every file below `path`."""
    out = {}
    for root, _, files in os.walk(path):
        for name in files:
            full = os.path.join(root, name)
            with open(full, "rb") as f:
                out[os.path.relpath(full, path)] = f.read()
    return out


def test_the_command_line_is_refused_by_name():
    assert refused(ref.parse, ["--color", "x"]) == "unknown flag --color"
    assert refused(ref.parse, ["--module"]) == "flag --module needs a value"
    assert refused(ref.parse, ["--module", "a", "--html", "x", "--html", "y"]) == "flag --html given twice"
    assert refused(ref.parse, ["--site", "s"]) == "no --module"
    assert refused(ref.parse, ["--module", "a", "--tasks-dir", "t"]) == "--tasks-dir and --catalogue go together"
    opts = ref.parse(["--site", "s", "--host-lib", "a", "--host-lib", "b", "--module", "m", "--module", "n", "--html", "h"])
    assert opts == {"site": "s", "host_lib": ["a", "b"], "module": ["m", "n"], "html": "h"}, opts


def test_the_public_names_are_exactly_all():
    assert ref.public_names(documented) == ["Column", "Frame", "KindError", "LIMIT", "make"]
    no_all = importlib.import_module("fixtures.no_all")
    assert refused(ref.public_names, no_all) == "fixtures.no_all has no __all__, so it has no public names"
    missing = importlib.import_module("fixtures.missing_name")
    assert refused(ref.public_names, missing) == "fixtures.missing_name.__all__ names gone, which the module does not have"


def test_each_public_name_has_a_kind():
    kinds = [ref.kind_of(getattr(documented, n)) for n in documented.__all__]
    assert kinds == ["class", "class", "exception", "data", "function"], kinds
    assert ref.kind_of(len) == "function"


def test_a_class_lists_the_members_its_package_defines():
    assert ref.class_members(documented.Frame) == [
        ("default", "attribute"),
        ("empty", "method"),
        ("head", "method"),
        ("parse", "method"),
        ("shared", "method"),
        ("str", "property"),
        ("width", "property"),
    ]
    # `Exception.args` and `with_traceback` are not the package's.
    assert ref.class_members(documented.KindError) == []


def test_a_documented_package_passes_the_check():
    assert ref.undocumented([documented]) == []


def test_the_check_names_every_name_without_a_docstring_of_its_own():
    assert ref.undocumented([undocumented]) == [
        "fixtures.undocumented.Base.marker",
        "fixtures.undocumented.Base.size",
        "fixtures.undocumented.Child",
        "fixtures.undocumented.Child.marker",
        "fixtures.undocumented.Child.run",
        "fixtures.undocumented.Child.size",
        "fixtures.undocumented.VALUE",
        "fixtures.undocumented.silent",
    ]


def test_an_example_uses_what_it_names_and_the_methods_one_class_has():
    objects, methods = ref.surface([documented])
    source = "\n".join(
        [
            "import pyarrow as pa",
            "import fixtures.documented as fd",
            "from fixtures.documented import make",
            "from fixtures import documented",
            "frame = make([1])",
            "fd.Frame.empty().nothing",
            "documented.LIMIT",
            "frame.head(2)",
            "frame.keys()",
            "pa.table({})",
            "print(fd)",
        ]
    )
    # `pa.table` is pyarrow's name, and `keys` a method of `dict`, not the package's.
    assert ref.example_uses(source, [DOC], objects, methods) == [
        "fixtures.documented.Frame",
        "fixtures.documented.Frame.empty",
        "fixtures.documented.Frame.head",
        "fixtures.documented.LIMIT",
        "fixtures.documented.make",
    ]
    # `import fixtures.documented` binds the package's root name.
    plain = "import fixtures.documented\nfixtures.documented.make([])\n"
    assert ref.example_uses(plain, [DOC], objects, methods) == ["fixtures.documented.make"]


def test_a_method_two_classes_have_is_not_linked():
    objects, methods = ref.surface([documented, undocumented])
    assert methods["run"] == ["fixtures.undocumented.Base.run", "fixtures.undocumented.Child.run"]
    source = "import fixtures.documented as fd\nx = fd.make([])\nx.run()\nx.shared()\n"
    assert ref.example_uses(source, [DOC, "fixtures.undocumented"], objects, methods) == [
        "fixtures.documented.Frame.shared",
        "fixtures.documented.make",
    ]


def _tasks(root, dirs, catalogue):
    tasks_dir = os.path.join(root, "tasks")
    for name, source in dirs.items():
        os.makedirs(os.path.join(tasks_dir, name))
        if source is not None:
            with open(os.path.join(tasks_dir, name, "example.py"), "w", encoding="utf-8") as f:
                f.write(source)
    path = os.path.join(root, "catalogue.json")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(catalogue, f)
    return tasks_dir, path


CATALOGUE = [
    {"rank": 2, "slug": "make-a-frame", "question": "How do I make a frame?"},
    {"rank": 10, "slug": "read-the-head", "question": "How do I read the first `n` rows?"},
    {"rank": 11, "slug": "a-gap", "question": "How do I do what is not built?"},
]


def test_the_tasks_are_read_in_rank_order():
    tasks_dir, catalogue = _tasks(
        "tasks_order",
        {"10-read-the-head": "x.head()\n", "2-make-a-frame": "y\n", "11-a-gap": None},
        CATALOGUE,
    )
    assert ref.tasks(tasks_dir, catalogue) == [
        (2, "make-a-frame", "How do I make a frame?", "y\n"),
        (10, "read-the-head", "How do I read the first `n` rows?", "x.head()\n"),
    ]


def test_a_task_directory_outside_the_catalogue_is_refused():
    tasks_dir, catalogue = _tasks("tasks_unknown", {"3-not-there": "x\n"}, CATALOGUE)
    assert refused(ref.tasks, tasks_dir, catalogue) == "the task directory 3-not-there is not <rank>-<slug> of a catalogue entry"
    tasks_dir, catalogue = _tasks("tasks_rank", {"3-make-a-frame": "x\n"}, CATALOGUE)
    assert refused(ref.tasks, tasks_dir, catalogue) == "the task directory 3-make-a-frame has rank 2 in the catalogue"
    tasks_dir, catalogue = _tasks("tasks_name", {"make-a-frame": "x\n"}, CATALOGUE)
    assert refused(ref.tasks, tasks_dir, catalogue) == "the task directory make-a-frame is not <rank>-<slug> of a catalogue entry"


def test_each_object_lists_the_tasks_that_use_it_in_rank_order():
    objects, methods = ref.surface([documented])
    task_list = [
        (2, "make-a-frame", "Q2", "from fixtures.documented import make\nmake([]).head()\n"),
        (10, "read-the-head", "Q10", "import fixtures.documented as fd\nfd.make([]).head()\n"),
    ]
    assert ref.examples_by_object(task_list, [DOC], objects, methods) == {
        "fixtures.documented.Frame.head": [("make-a-frame", "Q2"), ("read-the-head", "Q10")],
        "fixtures.documented.make": [("make-a-frame", "Q2"), ("read-the-head", "Q10")],
    }


def test_the_examples_rubric_escapes_the_question():
    assert ref.rst_text("a `b` *c* <d> e_f |g| \\h") == "a \\`b\\` \\*c\\* \\<d\\> e\\_f \\|g\\| \\\\h"
    assert ref.example_lines([]) == []
    assert ref.example_lines([("read-the-head", "How do I read the first `n` rows?")]) == [
        "",
        ".. rubric:: Tested examples",
        "",
        "- `How do I read the first \\`n\\` rows? <../../examples/read-the-head/>`__",
    ]


def test_the_pages_are_written_from_all():
    assert ref.index_page([documented]) == (
        "komira Python API reference\n"
        "===========================\n"
        "\n"
        "Every public name of the package, generated by Sphinx autodoc from its docstrings. Each object"
        " links the `tested examples <../../examples/>`__ that use it.\n"
        "\n"
        ".. toctree::\n"
        "   :maxdepth: 2\n"
        "\n"
        "   fixtures.documented\n"
    )
    page = ref.module_page(documented)
    assert page.startswith("``fixtures.documented``\n=======================\n\n.. py:module:: fixtures.documented\n"), page
    for line in [
        ".. autoclass:: fixtures.documented.Frame",
        "   .. autoattribute:: fixtures.documented.Frame.default",
        "   .. automethod:: fixtures.documented.Frame.empty",
        "   .. autoproperty:: fixtures.documented.Frame.width",
        ".. autoexception:: fixtures.documented.KindError",
        ".. autofunction:: fixtures.documented.make",
        ".. autodata:: fixtures.documented.LIMIT",
        "   :no-value:",
    ]:
        assert "\n" + line + "\n" in page, line
    sections = [line for line in page.splitlines() if line in ("Classes", "Exceptions", "Functions", "Data")]
    assert sections == ["Classes", "Exceptions", "Functions", "Data"], sections
    # A module with no class has no Classes section.
    assert "Classes" not in ref.module_page(importlib.import_module("fixtures.bad_markup"))


NAMES = [
    "fixtures.documented\tfixtures.documented.html#module-fixtures.documented",
    "fixtures.documented.Column\tfixtures.documented.html#fixtures.documented.Column",
    "fixtures.documented.Column.label\tfixtures.documented.html#fixtures.documented.Column.label",
    "fixtures.documented.Column.str\tfixtures.documented.html#fixtures.documented.Column.str",
    "fixtures.documented.Frame\tfixtures.documented.html#fixtures.documented.Frame",
    "fixtures.documented.Frame.default\tfixtures.documented.html#fixtures.documented.Frame.default",
    "fixtures.documented.Frame.empty\tfixtures.documented.html#fixtures.documented.Frame.empty",
    "fixtures.documented.Frame.head\tfixtures.documented.html#fixtures.documented.Frame.head",
    "fixtures.documented.Frame.parse\tfixtures.documented.html#fixtures.documented.Frame.parse",
    "fixtures.documented.Frame.shared\tfixtures.documented.html#fixtures.documented.Frame.shared",
    "fixtures.documented.Frame.str\tfixtures.documented.html#fixtures.documented.Frame.str",
    "fixtures.documented.Frame.width\tfixtures.documented.html#fixtures.documented.Frame.width",
    "fixtures.documented.KindError\tfixtures.documented.html#fixtures.documented.KindError",
    "fixtures.documented.LIMIT\tfixtures.documented.html#fixtures.documented.LIMIT",
    "fixtures.documented.make\tfixtures.documented.html#fixtures.documented.make",
]


def test_the_build_writes_the_pages_and_the_names_list_and_nothing_else():
    examples = {"fixtures.documented.make": [("make-a-frame", "How do I make a frame?")]}
    ref.build_html([documented], examples, os.path.abspath("html_a"), os.path.abspath("scratch_a"))
    files = tree("html_a")
    for page in ("index.html", "fixtures.documented.html", "genindex.html", "search.html", "searchindex.js"):
        assert page in files, sorted(files)
    assert ".buildinfo" not in files and "objects.inv" not in files, sorted(files)
    assert not any(p.startswith("_sources") for p in files), sorted(files)
    assert files["names.tsv"].decode().splitlines() == NAMES, files["names.tsv"].decode()
    page = files["fixtures.documented.html"].decode()
    assert 'href="../../examples/make-a-frame/"' in page, page
    assert "How do I make a frame?" in page
    # Single backticks are code.
    assert 'The first <code class="docutils literal notranslate"><span class="pre">n</span></code> rows.' in page, page
    # `-> str` of `Column.label` is Python's `str`: no link to either `.str`
    # property, and no warning that two match (the build passed).
    assert 'title="fixtures.documented.Column.str"' not in page, page
    assert 'title="fixtures.documented.Frame.str"' not in page, page
    # The same inputs give the same bytes.
    ref.build_html([documented], examples, os.path.abspath("html_b"), os.path.abspath("scratch_b"))
    assert tree("html_b") == files


def test_a_docstring_sphinx_cannot_read_fails_the_build_with_its_warnings():
    bad = importlib.import_module("fixtures.bad_markup")
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        message = refused(ref.build_html, [bad], {}, os.path.abspath("html_bad"), os.path.abspath("scratch_bad"))
    assert message.startswith("Sphinx gave ") and message.endswith(" warning(s), and a warning fails the reference"), message
    said = err.getvalue()
    assert "Inline emphasis start-string without end-string." in said, said
    assert "scratch_bad" not in said, said


def test_the_check_alone_fails_with_every_undocumented_name():
    err = io.StringIO()
    with contextlib.redirect_stderr(err):
        message = refused(ref.run, ["--site", "s", "--module", "fixtures.undocumented"])
    assert message == (
        "8 public name(s) have no docstring: fixtures.undocumented.Base.marker, fixtures.undocumented.Base.size,"
        " fixtures.undocumented.Child, fixtures.undocumented.Child.marker, fixtures.undocumented.Child.run,"
        " fixtures.undocumented.Child.size, fixtures.undocumented.VALUE, fixtures.undocumented.silent"
    ), message
    assert err.getvalue().splitlines()[0] == "reference: fixtures.undocumented.Base.marker has no docstring", err.getvalue()
    ref.run(["--site", "s", "--module", DOC])
    assert not os.path.exists("html"), os.listdir(".")


def test_a_property_with_no_getter_is_undocumented():
    class Holder:
        """A class whose property has no getter."""

        hidden = property()

    Holder.__module__ = DOC
    assert ref.class_members(Holder) == [("hidden", "property")]
    assert ref._member_documented(Holder, "hidden", "property") is False


def test_the_command_exits_1_with_the_reason_last():
    saved = sys.argv
    err = io.StringIO()
    sys.argv = ["reference.py", "--site", "s", "--module", "fixtures.no_all"]
    try:
        with contextlib.redirect_stderr(err):
            ref.main()
    except SystemExit as e:
        assert e.code == 1, e.code
    else:
        raise AssertionError("main() did not exit")
    finally:
        sys.argv = saved
    assert err.getvalue() == "reference: fixtures.no_all has no __all__, so it has no public names\n", err.getvalue()
    sys.argv = ["reference.py", "--site", "s", "--module", DOC]
    try:
        ref.main()
    finally:
        sys.argv = saved


def main():
    tests = [(n, f) for n, f in sorted(globals().items()) if n.startswith("test_") and callable(f)]
    for _, test in tests:
        test()
    print("reference: {} tests".format(len(tests)))


if __name__ == "__main__":
    main()
