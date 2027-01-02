# Releases

What komira publishes today, and how another repository pins a version of it.

## What exists today

**komira publishes to two channels: the mopm registry and PyPI.** A push to `main` builds the release
set (`.github/workflows/release.yml`: the packages, `release.json` and its set
hash, kept as a workflow artifact, [docs/ci.md](ci.md#releaseyml-the-release))
and publishes the libraries that moved to mopm to the mopm
registry `beta` and then, when beta committed them, to the registry `prod`, each as one group at the
same version `0.1.<run number>` (the same bytes on both), through the jobs `mopm-stage`, `beta-*` and
`prod-*` of the same workflow, each package built for linux-64 and osx-arm64
([docs/ci.md](ci.md#the-mopm-jobs)). Until the beta registry trusts this workflow as a publisher, a
push fails at `beta-stage` and publishes to neither ([docs/ci.md](ci.md#before-the-first-release)). The Python package `komira` is published by `pypi.yml` (the
Linux x86_64 wheel) and `pypi-macos-arm64.yml` (the macOS arm64 wheel): to TestPyPI on a push to
`main` that changes more than documentation, and to PyPI by their daily promotion
([docs/ci.md](ci.md#pypiyml-publishing-the-python-package), [install.md](install.md)). The npm
packages (`@komira-ai/komira` and its linux-x64 platform package, `//release:npm_packages`) are built and
tested by `npm.yml` on the same pushes, and published to npm by it while `release/npm_publish.txt` says
`publish: on`, the owner's go, which it says
([docs/ci.md](ci.md#npmyml-publishing-the-npm-packages)). Nothing is
published for linux-arm64, and no workflow builds for it. The earlier conda channels on prefix.dev are no longer
published to. Two checks that the retired build stage made are not
made by this build and are not enforced until mopm's publish path re-creates
them: that every package's requirements are inside the set (requirement
closure), and the refusal of a duplicate key in a JSON file; the header of
`release/ci/release_lib/set_json.zig` lists what was dropped. Read the sections below about uploading, channels and the
publish step as the design of that step, not as something a push does today.

Komira has no release tags and no version number of its own: a version of
komira is a commit, and the packages above carry `0.1.<n>`, numbered by the
workflow that publishes them. The uploads that exist are the mopm and PyPI
jobs above. What the build produces from a program is
described in release machines: a relocatable
bundle, a reproducible tarball of it, and an OCI image layout. The build rules
only write these files; publishing them is the step a release machine runs
after the build and its gates.

The `version` that a bundle carries is an attribute of that bundle's
`mojo_bundle` target. It names the program, not komira: two bundles in one
repository can carry different versions, and the build checks only that the
string is a plain version (`0.1.0`, `1.2.3+build.4`).

## Conda packages

Every Mojo library has a conda package target, `<name>_conda`, declared by the
`mojo_library` macro (`conda = False` opts out); nobody writes one. The package
is a directory: one file, `lib/mojo/<name>.mojoc`, which the compiler finds on
its default import path, packed as a `.conda`, with the artifact manifest (a
format of the retired kci) and a metadata file. The build writes it and uploads nothing. Which
packages are published is the reviewed list of artifact
declarations (`release/artifacts.textproto`), not a rule of the build, and a name and version in a registry are
permanent in practice, so the first upload is gated. A library that cannot be
packaged still has a target that builds, holding the reason. The layout, the
versioning (the package version is the Mojo compiler version, the release
iteration is the conda build number) and the metapackage are in
[packaging/conda](../packaging/conda/README.md).

The SQL shell, `komira-sql`, is a program, released beside the libraries as two artifacts of the
release set, after them and outside the metapackage `komira_all`: `komira-sql`, an archive for
the platform (`komira-sql-<version>-<build>-linux-x86_64.tar.gz`), and `komira_sql`, a conda
package of kind `program`. Both hold `bin/komira-sql` and, in `lib/komira-sql/`, libkomira and the
Mojo runtime, so the shell needs nothing else installed; its conda package requires no Mojo
compiler (`tools/build/package/program.bzl`). Like every package of the set, they are kept with
the release workflow's artifact and published to no channel. How to install and use the shell is [sql_shell.md](sql_shell.md).

An uploader reads only a package target's `[release]` sub-target, which exists
only for a stamped build that carries its source commit; the unstamped
build-number-0 files the other sub-targets produce are for development and
claim a permanent name if uploaded. Before uploading, the publish job
re-derives the version, build number, build string and commit with
`release_version.sh` at a clean full-history checkout and compares them with
the manifest and metadata; that
and the rest of the publish step are in the README.

A project that uses a package lists the komira channel and Modular's `max`
channel (or already depends on `mojo`, which pulls the same pinned compiler,
`mojo-compiler ==<the package's version>`); the snippet is in the README.

### Declaring a library

A library is published once `release/artifacts.textproto` declares it. A
library that builds and whose tests pass is not declared on that alone: a
published name is permanent, and the people who will depend on it read its
tests, not its source. The pull request that declares a library is opened with
the [declare template](../.github/PULL_REQUEST_TEMPLATE/declare.md)
(`gh pr create --template declare.md`, or `?template=declare.md` on the
compare page), whose testing plan the release approver reads before
approving. For every library it declares, the plan states:

- what is tested: each test the build runs, what it proves and which defect
  it would catch;
- the mutants: each defect planted to see a test go red, the command and its
  result line, and every planted defect that no test caught (a surviving
  mutant), with why it is accepted or the test that now catches it;
- deadlines: every operation that can block, its deadline and the test that
  proves it fires, or that it has none;
- untested composition: what a user will combine the library with that no
  test exercises.

A declaration whose plan leaves a part empty waits. The plan lives in the pull
request, not in the repository: what the build enforces is the tests
themselves (`test_srcs`) and the README examples the release machine runs.

## Pinning komira from another repository

A repository that builds Mojo with komira's rules names komira as its `komira`
cell and pins it to a commit, either as a git external cell or as a git
submodule. [Using komira from another
repository](../tools/build/README.md#using-komira-from-another-repository)
has the configuration, the two files to copy, and what keeps the consumer's
cache entries equal to a standalone checkout's.

Pin by the 40-hex `commit_hash`, not by a branch or a tag: a branch moves,
and upgrading komira is then one change to that line. Buck2 fetches the whole
repository once per commit.

## Held

These parts of a release machine's publish step are not described here
because the libraries that implement them are not part of this repository
yet:

- The upload of conda packages of the release set, their other platforms (linux-aarch64 and
  macOS) and Python wheels of the Mojo libraries. (The mopm packages above are published for
  linux-64 and osx-arm64; linux-aarch64 is not built for them.)
- Package channels, and the rules for which writers each channel admits.
- Copying and promoting a container image between registries by digest.
- A release version shared by every artifact, and the procedure for cutting
  one.

Each lands with its own section when its code does.
