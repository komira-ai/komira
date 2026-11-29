"""The version of the Mojo compiler the tree builds with, read from its pin.

The platform table pins the compiler once per row (`mojo_compiler`, tools/build/platforms/table.bzl).
The version is read from that pin's asset name (`mojo_compiler_<version>_<subdir>.conda`), so the
table stays the one place a compiler version is written: a `mojo_conda` labels its file with it
(`mojo = mojo_version()`), and a `mojo_doc_json` golden's `@MOJO_VERSION@` stands for it
(tools/build/mojo/doc.bzl).
"""

load("@komira//tools/build/platforms:table.bzl", "asset")

# The compiler's version, e.g. "1.2.0".
MOJO_VERSION = asset("linux-x86_64", "mojo_compiler")["name"].split("_")[2]

def mojo_version():
    """The version of the compiler the tree builds with: what a `mojo_conda` packs for."""
    return MOJO_VERSION
