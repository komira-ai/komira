"""The provider of a README gate's `[tests][readme][docblocks]` sub-target (tools/build/mojo/readme.bzl): the arguments file of the
Mojo program docblocks runs the README's ```mojo blocks with (shim.zig), and the inputs it names."""

DocblocksMojoInfo = provider(fields = {
    # The arguments file: `@programs`, the directory of the gate's programs, each example's program and the gate's build of
    # it; `@runtime-lib`, the Mojo runtime's library directory; `@run`, the gate's `--env` and `--lib-dir` arguments. One
    # argument per line, each path under ACTION_DIR_TOKEN (tools/build/mojo/test_runtime.bzl).
    "args": provider_field(typing.Any),
    # What the file names (the gate's programs, the runtime's and the C libraries): hidden inputs of the action that reads it.
    "inputs": provider_field(typing.Any),
})
