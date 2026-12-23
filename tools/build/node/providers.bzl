"""The provider the Node test rule `node_binding_test` of defs.bzl returns.

`node_binding_test` runs `node --test` as a build action, so building one is
running it (defs.bzl), and it gives no ExternalRunnerTestInfo. NodeTestInfo
says a target is such a test, for a rule that must tell a test from any other
target without building it: the surface capability matrix
(tools/build/lint/surface_capability_matrix.bzl) counts a cell its row names
a Node test for. No load, so a lint can load it without the rules.
"""

NodeTestInfo = provider(
    doc = "A Node test of defs.bzl (`node_binding_test`): building the target runs the test files `srcs` with `node --test`, and its output exists only if they passed.",
    fields = {
        "srcs": provider_field(list[Artifact]),
    },
)
