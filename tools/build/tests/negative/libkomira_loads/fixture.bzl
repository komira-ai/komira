"""The library shape of the fixture graph (BUCK)."""

load("@komira//tools/build/mojo:defs.bzl", "mojo_library")

def fixture_lib(name, **kwargs):
    """A mojo_library of one file, `fix_<name>/__init__.mojo`, imported as `fix_<name>`."""
    mojo_library(
        name = name,
        srcs = ["fix_{}/__init__.mojo".format(name)],
        conda = False,
        import_name = "fix_" + name,
        readme = False,
        **kwargs
    )
