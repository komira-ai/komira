"""The library shape of the fixture (BUCK)."""

load("@komira//tools/build/mojo:defs.bzl", "mojo_library")

def door_lib(name, **kwargs):
    """A mojo_library of one file, `door_<name>/__init__.mojo`, imported as `door_<name>`."""
    mojo_library(
        name = name,
        srcs = ["door_{}/__init__.mojo".format(name)],
        conda = False,
        import_name = "door_" + name,
        readme = False,
        **kwargs
    )
