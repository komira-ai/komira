# The graph of a Mojo library: `[graph]`

The sub-target is in [`graph.bzl`](graph.bzl); the tools it runs are in [graph/](graph/README.md); the
other Mojo rules are in [README.md](README.md).

```sh
./buck2 build //tools/build/examples:hellopkg[graph]                 # a library's sources
./buck2 build tests//functional/mojo_graph:graphreal[tests][graph]   # a library's welded tests
./buck2 build //tools/build/mojo/graph:repo                          # every library of //src in one directory
```

- **Who has it.** A `mojo_library` has `[graph]` over its `.mojo` `srcs`, and, when it has `test_srcs`,
  `[tests][graph]` over them. A `mojo_test` has `[graph]` over its `srcs` and `main`. A
  `mojo_adopted_library` has both, like a `mojo_library`. Other files of `srcs` are not read. A
  `mojo_library` refuses a `test_srcs` file named `graph.mojo`, whose test's sub-target would be
  `[tests][graph]` too.
- **What runs.** One action, category `graph_index`, of the pinned `graph_index` driver. The driver runs an
  indexer over the sources and writes three outputs below `<name>.graph/` (`<name>.tests.graph/` for the
  tests):

  ```
  files/       one <source name>.kgfi per source; the source name is its path in its cell
  public.syms  the symbols the sources make public, one per line, sorted
  graph.key    the digests the outputs follow
  ```

  `[graph]` is `files/`, and `[graph][public.syms]` and `[graph][key]` are the other two. The symbols of
  `public.syms` are named under the package `//<package>:<name>` (the label without its cell; the tests
  are `//<package>:<name>[tests]`).
- **The indexer.** By default, `syntactic`, built from the same pinned archive: a Mojo `def`, `fn`,
  `struct`, `trait`, `alias` or `comptime` at the start of a line is a definition, and it is public when
  its name does not start with `_`. A definition's symbol has one namespace per segment of its source's
  name without the extension, then the definition: `def f` of `p/lib/__init__.mojo` is
  `p/lib/__init__/f().`, not `p/lib/f().`, since the indexer reads files, not Mojo's packages. A target
  may name another program in `graph_indexer`; any program of the protocol in
  [graph/README.md](graph/README.md#the-indexer-protocol) will do.
- **The key.** `graph.key` is text:

  ```
  graph.key 1
  indexer <sha256 of the indexer>
  src <sha256> <source name>        one per source, sorted by name
  dep <sha256>                      one per direct dependency's public.syms, sorted
  doc none
  key <sha256 of every byte above>
  ```

  The action reads only the `public.syms` of each direct dependency, nothing else of it. So a change to a
  dependency's function bodies leaves the key of every dependent as it was, and a change to its public
  symbols changes the `dep` line and the `key` line of each direct dependent. The tests' `[graph]` has the
  library itself as a dependency, then the `test_deps`. A library with no `[graph]` in its `deps` (a
  `prebuilt_mojo_library`, a C library) contributes no `dep` line. The key holds no API JSON (`doc none`):
  nothing here hands the driver one.
- **The snapshot.** `//tools/build/mojo/graph:repo` copies the `[graph]` of every library of
  [`//src/scip_mojo:libraries.bzl`](../../../src/scip_mojo/libraries.bzl), and of `scip_markdown` and
  `scip_mojo`, into one directory: `<package>/<name>/` holds the library's `files/`, `public.syms` and
  `graph.key`, and `<package>/<name>/tests/` those of its tests. `index.tsv` lists them: the line
  `graph_repo 1`, then one `<label>\t<directory>` line per graph, sorted. It is an output only. Nothing in
  the build reads it. A label listed twice, one with no `[graph]`, and two graphs that would take one
  directory (`//p/L:tests` and the tests of `//p:L`) fail the target, naming them.
- **What is public.** The snapshot holds symbol names, source paths and source lines, so
  `//tools/build/mojo/graph:public` holds it to the rules the repository's own tree is held to
  (`//:public_boundary`: the same date window, and the private deny list when the build is given one),
  with its own ledgers. They hold only what the tree's ledger holds of the same sources when it reaches
  a `.kgfi` object (a test's pinned calendar day in a constant's name); any other finding fails the
  build, and a word of the deny list cannot be held.

## Tests

- `tests//functional/mojo_graph:graph_key_stability`
  ([`graph_key_test.zig`](../tests/functional/mojo_graph/graph_key_test.zig)): the key follows the
  dependencies' public symbols and not their bodies. It also checks that every line of a key is the digest
  of what it names, the exact `public.syms` of a real library under the default indexer, and the tests'
  key over the library's symbols. A `mojo_test` whose `main` is not one of its `srcs` gets a `src` line,
  an index and public symbols for both.
- `tests//functional/mojo_graph:graph_repo_layout`
  ([`graph_repo_test.zig`](../tests/functional/mojo_graph/graph_repo_test.zig)): a snapshot of two
  libraries holds `index.tsv` byte for byte, each library's and its tests' outputs in their directories,
  and nothing else.
- `tests//functional/mojo_graph:graph_public_refuses_a_leak`
  ([`graph_public_test.zig`](../tests/functional/mojo_graph/graph_public_test.zig)): the public
  boundary check run over the `[graph]` of a library that defines a word of a deny list fails, naming
  each line of `public.syms` and of the `.kgfi` file that holds it, and passes over one that does not.
- Selector agreement over landed commits: [graph/README.md](graph/README.md#selector-agreement).
