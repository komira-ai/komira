"""Load-time cases of `compiler_override_refusal` (tools/build/toolchains/defs.bzl), run by this package's BUCK."""

load("@komira//tools/build/toolchains:defs.bzl", "compiler_override_refusal")

_REFUSED = "komira_mojo_toolchains: `compiler` is overridden without {}: the SBOM of every program would name the table's compiler"

# (overrides of komira_mojo_toolchains, the refusal or None). An override of `compiler` must bring the pin
# of the package it unpacks; nothing else needs one, and the pin alone is allowed.
_CASES = [
    ({}, None),
    ({"watchdog_idle_secs": 0}, None),
    ({"mojo_version": "1.2.0"}, None),
    ({"compiler": "//c:mojo", "mojo_sha256": "0" * 64, "mojo_url": "c.conda", "mojo_version": "1.2.0"}, None),
    ({"compiler": "//c:mojo"}, _REFUSED.format("mojo_sha256, mojo_url, mojo_version")),
    ({"compiler": "//c:mojo", "mojo_version": "1.2.0"}, _REFUSED.format("mojo_sha256, mojo_url")),
    ({"compiler": "//c:mojo", "mojo_sha256": "0" * 64, "mojo_url": "c.conda"}, _REFUSED.format("mojo_version")),
]

def compiler_override_cases():
    """Fails the load unless compiler_override_refusal gives every case of _CASES its answer, exactly."""
    for overrides, want in _CASES:
        got = compiler_override_refusal(overrides)
        if got != want:
            fail("compiler_override_refusal({}) = {}, expected {}".format(repr(overrides), repr(got), repr(want)))
