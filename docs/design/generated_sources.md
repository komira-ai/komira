# Generated sources are build outputs

Status: decided, and built for every generated library of `src/` that is not a mopm package. Generated source is
produced by the build and is not committed. This reverses the earlier decision of this document, which committed the
output beside a freshness check. "The migration" says which libraries still commit theirs.
Reference for the mechanism: [tools/build/gen/README.md](../../tools/build/gen/README.md).

## What is a generated library built from?

Some libraries are not written by hand. `mojo_aws_client`, `mojo_gcp_client`, `mojo_proto_library` and
`mojo_db_proto_library` run a generator (`aws-client-gen`, `protoc-gen-mojo` and its siblings, from
[tools/build/proto-codegen](../../tools/build/proto-codegen)) over a pinned input (a service model or `.proto`
files) and compile the output.

The generator runs as a build action, `<name>_gen`, and `<name>` is compiled from what it wrote. The checkout holds the
BUCK file, the tests and the README. The library's welded tests run over the generated code as they run over a
written library's, so no `.mojoc` exists unless they pass.

The AWS and Google Cloud clients and the row types `db_sqlite` tests with are of this form;
[built.bzl](../../tools/build/gen/built.bzl) lists them. `src/aws_logs`, for example, holds no generated file.

## Why not commit the output?

The output was committed so that a reviewer saw it in the diff, and so that a tool that reads a checkout's files could
see every source. The cost of that is paid by changes that have nothing to do with generated code:

- **Conflicts.** Two pull requests that each change one input rewrite the same generated files, so they conflict where
  their inputs do not. [plan_vocabulary_without_conflicts.md](plan_vocabulary_without_conflicts.md) measures this for
  `plan_proto`.
- **Diffs nobody reads.** A generator change carries the regenerated output of every library it touches, and the
  written change is a small part of it.
- **A second copy to keep equal.** The committed files needed a check that they are what the generator writes, a
  command to rewrite them, and an author who runs it after every merge.

A build output has none of these. The generation action's inputs are the model or the `.proto` files, the rule's
attributes and the generator, so a change to any of them regenerates the output, and nothing can be out of date.

## How does a reviewer see what a generator change does?

- **The generator's golden tests.** `tests//functional/aws_codegen` and `tests//functional/proto_codegen` run the
  generators over small and pinned inputs and compare the output, byte for byte, with files committed in their
  `golden/` directories. Those files stay committed: they are expected outputs that a person checked, not sources of a
  library. A change to what a generator writes changes them in the same pull request, and that is the diff to review.
  `logs_pure.mojo` is one: the module of `aws_logs`'s operation, without its endpoint section.
- **The library's own tests**, which hold what the generated code does: the exact requests, the decoded responses, the
  endpoints.
- **The output itself**, for one library, before and after a change:

  ```text
  ./buck2 build komira//src/aws_logs:aws_logs_gen --show-output
  ```

A change of an input (a model pin, a `.proto`) is reviewed as that input, with the tests of the library it feeds.

## Do the checks still read the generated code?

Yes. The checks that look for libraries or Mojo files in the checkout would not see a library that commits no source.
Each such library of `src/` has a line in [built.bzl](../../tools/build/gen/built.bzl) and does not load without it.
`//:pointer_lint_generated` and `//:runtime_choice_lint_generated` run the pointer lint and the runtime lint over the
generator output of every library listed there, and
`//release:unpublished_cases` counts each as a library that is published or says why not. The public boundary check
reads the files of the checkout only: what a generator copies from its inputs is not in the repository.

## What stays committed?

- The inputs: komira's own `.proto` files, and the pins of the third-party ones. The botocore service models and the
  googleapis `.proto` files are fetched from archives pinned by sha256
  ([third_party/botocore/BUCK](../../third_party/botocore/BUCK),
  [tools/vendor/googleapis/BUCK](../../tools/vendor/googleapis/BUCK)), and each model has a sha256 of its own.
- The golden files of the generators' tests.
- The tests and the README of each generated library.

## Is the output the same everywhere?

Yes, and it is tested. Every emitter writes its header through one function, and the output has no host path, time or
user. The generators are Linux tools, so a build for any target platform, macOS included, runs them on a Linux worker.
`komira//tools/build/gen:built_from_generator` has a test for each library of `built.bzl`, which holds the output of the
build it runs in equal, byte for byte, to the output for `linux-x86_64` and, for an AWS client, for `linux-arm64`. The
libraries generated from `.proto` files have no `linux-arm64` configuration yet: the protoc toolchain does not serve that
platform (`proto-toolchain-x86-64` of [limits.tsv](../../tools/build/platforms/limits.tsv)). A pull request builds the
tests for Linux, and the release's macOS build builds them for `darwin-arm64` (`DARWIN_SRC_CHECKS` of
[darwin_src.bzl](../../release/darwin_src.bzl)), so a macOS output that differs is found after the merge. The same tests
hold that each library is compiled from that output and that the output pins the digests of the inputs the build has now:
the sha256 of a service model's or a ruleset's bytes, and of a `.proto` file's descriptor without its comments.

## What does a generated file look like?

The first line is `# @generated by <generator> version <n>`. The lines after it pin each input by name and sha256
(by name only in a library built with `one_declaration_per_file`, below), and the last says not to edit the file and
gives the regeneration command, which only a library that still commits its sources needs
([header.rs](../../tools/build/proto-codegen/src/header.rs)). A tool that must tell a generated file from a written one
matches the token on line 1 and nowhere else.

Source files stay under 1000 lines (Mojo hangs on very large files). The generator splits a module that would reach
the limit into a facade module and a `_parts/` directory.

`src/plan_proto`, which still commits its sources, is split another way, because several changes of its `.proto` files
are open at once: a facade per `.proto` file and two files per message or enum, `_decl` (the declaration) and `_next`
(the re-export of it and of the declarations after it), with no digest of the input in the header
(`one_declaration_per_file` of `mojo_proto_library`, [tools/build/mojo/README.md](../../tools/build/mojo/README.md),
"Generated files under 1000 lines"). A changed declaration then rewrites its `_decl` file and that file's lock line; an
added or removed one also rewrites the `_next` file before it, or the facade when it is the first.

## Coverage

Generated files are not measured, in either form. A generated source that is a build output is not staged for the
coverage gate. A committed one is set aside because its line 1 starts with `# @generated`. See "Generated sources" in
[the coverage README](../../tools/build/coverage/README.md). The tests of a generated library are written by hand; the
generated code is held by the layout probe (a client's first test) and by the generator's own tests.

## The migration

Two groups of libraries are still built from a committed `generated/<name>/` directory:

1. **The libraries [transition.bzl](../../tools/build/gen/transition.bzl) lists**: the generators' own fixtures, under
   `tools/build/proto-codegen`. No library of `src/` is on the list, and one put there is refused when
   `//tools/build/gen` loads. Converting a fixture is a commit that deletes its line and its directory. The list only
   shrinks: a new generated library commits nothing, and one of `src/` has its line in
   [built.bzl](../../tools/build/gen/built.bzl) from the start.
2. **The libraries of mopm packages** (a `mopm.toml` beside the BUCK file: `plan_proto` and the other `*_proto`
   packages, and the test fixtures of `proto_codec` and `wkt`). mopm reads a package's sources from its committed files,
   offline and without running a program, so these stay committed until mopm takes generated sources as an input of its
   own. They need no line in the list.

A committed directory of any other library is refused when its package loads, so the old form cannot come back by
accident. When both groups are empty, the committed form is deleted with its check and its command.

Until a library is converted, its committed directory is its only source: `<name>_fresh`, a hidden input of its compile,
regenerates, compares file by file and byte by byte, and on a difference fails with the command that rewrites the
directory:

```text
./buck2 run komira//tools/build/gen:regen -- <library target>
```

A repository that uses komira as a cell chooses per library: one with a committed directory is built from it, and one
without is built from the generator.

## Third-party text

The outputs are derived from third-party inputs: the AWS service models of botocore for the AWS clients, and googleapis
`.proto` files for the Google Cloud clients. Both are Apache-2.0. The root [NOTICE](../../NOTICE) records the
attribution, for the generated text that is still committed and for the text compiled into the packages.

## Links

- [tools/build/gen/README.md](../../tools/build/gen/README.md): the targets, the libraries that still commit, the
  regeneration verb.
- [tools/build/coverage/README.md](../../tools/build/coverage/README.md): "Generated sources" and the census.
- [tools/build/mojo/README.md](../../tools/build/mojo/README.md): the proto rules.
- [protobuf_grpc_and_codegen.md](protobuf_grpc_and_codegen.md): the generator for `.proto` files.
