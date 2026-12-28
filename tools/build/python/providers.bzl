"""The provider the Python test rules of defs.bzl return.

`py_test` and `python_binding_test` run their script as a build action, so
building one is running it (defs.bzl), and neither gives
ExternalRunnerTestInfo. PythonTestInfo says a target is such a test, for a
rule that must tell a test from any other target without building it: the
surface capability matrix (tools/build/lint/surface_capability_matrix.bzl)
counts a cell its row names a Python test for. No load, so a lint can load
it without the rules.
"""

PythonTestInfo = provider(
    doc = "A Python test of defs.bzl (`py_test`, `python_binding_test`): building the target runs `src`, and its output exists only if the test passed.",
    fields = {
        "src": provider_field(Artifact),
    },
)
