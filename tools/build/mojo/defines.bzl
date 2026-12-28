"""Per-target compile defines and assert level, and the memory cap of a test
run, for the Mojo rules (defs.bzl).

An unset attribute writes nothing: a target that sets none of them has the
same commands, and so the same action keys, as before the attributes existed.

    attribute (mojo_library)   attribute (mojo_test, mojo_binary)   effect
    test_assert_level          assert_level                         `-D ASSERT=<level>`
    test_defines               defines                              `-D <define>` each
    test_memory_cap_mib        memory_cap_mib (mojo_test only)      the run's memory cap (gate mojo --mem-cap-mib)

The build setting of mojo_binary, mojo_test and mojo_shared_lib (`runs_on`,
`host`: runs_on.bzl) is written between the assert level and the defines.

The mojo_library attributes reach each `test_srcs` build and run, and the
defines its coverage build; not the package's `mojo precompile`, the README's
examples, or a coverage run under kcov (which is not capped). A `-D` given to `mojo build` also reaches the code of every package
compiled into the program: a `.mojoc` holds no machine code, so its
compile-time parameters (`debug_assert`'s `ASSERT` among them) are settled in
the `mojo build` that generates the code.
"""

load(":runs_on.bzl", "SETTING_DEFINES")

# Mojo's `debug_assert` reads the define ASSERT: `none` turns every
# debug_assert off; `safe`, the compiler's default, keeps the ones declared
# `assert_mode="safe"`; `all` turns every one on; `warn` turns every one on and
# prints a failure instead of aborting.
ASSERT_LEVELS = ["none", "warn", "safe", "all"]

# The memory cap, in MiB of resident memory (`gate mojo --mem-cap-mib`), of a test compiled
# at ASSERT=none that names no cap. Such a test is a hostile-input test: with
# its bounds checks off, a length read from corrupt input can drive an
# allocation with no bound, and the cap kills the test instead of letting it
# exhaust the worker.
HOSTILE_INPUT_MEMORY_CAP_MIB = 4096

def define_args(where, level_attr, assert_level, defines_attr, defines, setting = None):
    """The `-D` arguments of a `mojo build`: the assert level first, then the
    build setting (`setting`, runs_on.bzl's setting_args), then each define in
    the order declared. `where` and the attribute names are for the messages.

    `setting` is None for a compile that has no build setting (a library's
    welded tests), whose defines may name MOPM_RUNS_ON and MOPM_HOST; a
    compile that has one refuses them, since its attributes set them."""
    args = []
    if assert_level != None:
        if assert_level not in ASSERT_LEVELS:
            fail("{}: {} `{}` is not one of {}".format(where, level_attr, assert_level, ", ".join(ASSERT_LEVELS)))
        args += ["-D", "ASSERT=" + assert_level]
    if setting != None:
        args += setting
    seen = {}
    for d in defines:
        name = d.split("=", 1)[0]
        if not regex_match("^[A-Za-z_][A-Za-z0-9_]*$", name):
            fail("{}: {} entry {} is not NAME or NAME=VALUE with NAME an identifier".format(where, defines_attr, repr(d)))
        if name == "ASSERT":
            fail("{}: {} sets ASSERT; set `{}` instead".format(where, defines_attr, level_attr))
        if setting != None and name in SETTING_DEFINES:
            fail("{}: {} sets {}; set `{}` instead".format(where, defines_attr, name, SETTING_DEFINES[name]))
        if name in seen:
            fail("{}: {} sets {} twice".format(where, defines_attr, name))
        seen[name] = True
        args += ["-D", d]
    return args

def memory_cap(where, cap_attr, cap, assert_level):
    """The cap in MiB, or None for an uncapped run. Unset: the hostile-input
    cap at ASSERT=none, else none; 0: none."""
    if cap == None:
        return HOSTILE_INPUT_MEMORY_CAP_MIB if assert_level == "none" else None
    if cap < 0:
        fail("{}: {} is {}; it must be a number of MiB, or 0 for no cap".format(where, cap_attr, cap))
    return cap if cap > 0 else None

def cap_flags(cap):
    """The gate's flags for a memory cap (`gate mojo --mem-cap-mib`), or []
    without a cap."""
    if cap == None:
        return []
    return ["--mem-cap-mib", str(cap)]

LIBRARY_DEFINE_ATTRS = {
    # See this file's docstring and ASSERT_LEVELS.
    "test_assert_level": attrs.option(attrs.string(), default = None),
    "test_defines": attrs.list(attrs.string(), default = []),
    "test_memory_cap_mib": attrs.option(attrs.int(), default = None),
}

BINARY_DEFINE_ATTRS = {
    "assert_level": attrs.option(attrs.string(), default = None),
    "defines": attrs.list(attrs.string(), default = []),
}

TEST_DEFINE_ATTRS = BINARY_DEFINE_ATTRS | {
    "memory_cap_mib": attrs.option(attrs.int(), default = None),
}
