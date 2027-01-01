# Generated sources are build outputs

Status: decided, and built for every generated library of `src/`, mopm packages included. Generated code is produced
by the build and is not committed, in any cell: not by a library of `src/`, a generator's own fixture, a fixture of the
`tests` cell or a repository that uses komira as a cell. Reference for the mechanism:
[tools/build/gen/README.md](../../tools/build/gen/README.md).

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

Committing the output would let a reviewer see it in the diff, and let a tool that reads a checkout's files see every
source. The cost is paid by changes that have nothing to do with generated code:

- **Conflicts.** Two pull requests that each change one input rewrite the same generated files, so they conflict where
  their inputs do not. [plan_vocabulary_without_conflicts.md](plan_vocabulary_without_conflicts.md) measures this for
  `plan_proto`.
- **Diffs nobody reads.** A generator change carries the rewritten output of every library it touches, and the
  written change is a small part of it.
- **A second copy to keep equal.** Committed files need a check that they are what the generator writes, a command to
  rewrite them, and an author who runs it after every merge.

A build output has none of these. The generation action's inputs are the model or the `.proto` files, the rule's
attributes and the generator, so a change to any of them runs the generator again, and nothing can be out of date.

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
what generated it ([header.rs](../../tools/build/proto-codegen/src/header.rs)). A tool that must tell a generated file
from a written one matches the token on line 1 and nowhere else. A generator whose text changes for the same inputs
bumps its version.

Source files stay under 1000 lines (Mojo hangs on very large files). The generator splits a module that would reach
the limit into a facade module and a `_parts/` directory.

`src/plan_proto` is split another way, because Mojo needs each generated file small: a facade per `.proto` file and two files per message or enum, `_decl` (the declaration) and `_next`
(the re-export of it and of the declarations after it), with no digest of the input in the header
(`one_declaration_per_file` of `mojo_proto_library`, [tools/build/mojo/README.md](../../tools/build/mojo/README.md),
"Generated files under 1000 lines").

## Coverage

Generated files are not measured. A generated source is a build output and is not staged for the coverage gate. The
reports of a package built with `mojo_package` still name the generated library's files, at the directory the build
writes them to (`<package>/generated/<name>/`, which the checkout never holds): covcheck counts a record of a file there
as outside the repository, as it counts the Mojo standard library, and a missing file anywhere else stays an error. The
gate also sets aside a file of the checkout whose line 1 starts with `# @generated`. See "Generated sources" in
[the coverage README](../../tools/build/coverage/README.md). The tests of a generated library are written by hand; the
generated code is held by the layout probe (a client's first test) and by the generator's own tests.

## What keeps a generated directory from being committed again?

Two checks:

- `komira//tools/build/gen:no_committed_generated` reads every path of the cells `komira` and `tests` and fails, naming
  each file, when a committed file is under a directory named `generated`. It has no exception.
- Every generating macro refuses, when its package loads, a library whose own directory `generated/<name>/` holds a
  file, in the cell `komira`, the cell `tests` and a repository that uses komira as a cell. The error says that generated
  code is produced by the build and is not committed (`library_form` in [defs.bzl](../../tools/build/gen/defs.bzl), its
  cases in [library_cases.bzl](../../tools/build/gen/library_cases.bzl)).

## Mopm packages

The libraries of mopm packages (a `mopm.toml` beside the BUCK file: `plan_proto` and the other `*_proto` packages) are
built from the generator like any other, and [built.bzl](../../tools/build/gen/built.bzl) lists each. Each `mopm.toml`
has a `[generated.<id>]` table whose `out` is the whole library directory, and `mojo_package(generated = ...)` gives
buildrules' `:lib` compile the output of the generator half of the package's `mojo_proto_library`.
[mopm_generated.bzl](../../tools/build/gen/mopm_generated.bzl) refuses a mopm package whose library sits in a directory
named `generated` unless its unit graph names a generate unit whose `out` is that directory and lists no committed
source of it. A table's `generator` is the generator's name and version (`protoc-gen-mojo 2`), which moves the keys of
the package's unit graph, so a version bump changes the table of every package it generates and their
`buildrules.mojo.lock.bzl` (`buildrules mojo sync`) in the same pull request. The test fixtures of `proto_codec` and `wkt` are built from their generator and have no such table: they
are test inputs, not the package's library. Each is a line of built.bzl.

## Third-party text

The outputs are derived from third-party inputs: the AWS service models of botocore for the AWS clients, and googleapis
`.proto` files for the Google Cloud clients. Both are Apache-2.0. The root [NOTICE](../../NOTICE) records the
attribution for the text compiled into the packages.

## Links

- [tools/build/gen/README.md](../../tools/build/gen/README.md): the targets, the macros' refusal of a committed
  directory, and the checks over the built libraries.
- [tools/build/coverage/README.md](../../tools/build/coverage/README.md): "Generated sources" and the census.
- [tools/build/mojo/README.md](../../tools/build/mojo/README.md): the proto rules.
- [protobuf_grpc_and_codegen.md](protobuf_grpc_and_codegen.md): the generator for `.proto` files.
