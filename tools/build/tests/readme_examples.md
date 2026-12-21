# Test 38: README examples

The checks of [test 38](README.md#38-readme-examples).

Case 38 of [`run_tests.sh`](run_tests.sh) is stale: its shell checks still
assert the previous outputs (one program per README, the old marker and
error texts), so it fails against the per-block tool until the self-test
slice of komira-ai/komira#1281 replaces it with targets. Until then the
per-block behaviour is pinned by the tool's welded Zig unit tests
(`:readme_examples_unit`) and by building the fixtures under
[`functional/readme_examples`](functional/readme_examples/ok/BUCK) (each
README's examples are gated tests, so the build fails if one fails); the
markers and failure texts below are what the targets produce, checked by
hand with the commands at the end, not by `run_tests.sh`.

A library's `README.md` examples are a welded test, `[tests][readme]`
([README examples](../mojo/README.md#readme-examples)): each example is a
program of its own, compiled and run as its own gated test, and the marker
holds one `PASS <target>:README.md:<line>` per example. The programs are
written by the Zig tool
[`//tools/build/readme_examples:tool`](../readme_examples/BUCK), whose
welded unit tests (`:readme_examples_unit`: what an example is, the two
modes, hidden lines, every refusal, line n of a program on README line n,
the runner, the line map and the command line) pass before any README is
read; the targets below check the whole path, the compile and run included.
[`functional/readme_examples/ok`](functional/readme_examples/ok/BUCK) builds a
README using every form (hidden lines, a `mojo module` example declaring a
decorated struct and a triple-quoted string, an example in a list item, a
`~~~~` fence quoting ```` ``` ````) and its marker starts with a PASS line;
[`functional/readme_examples/per_block`](functional/readme_examples/per_block/BUCK)
holds two ```` ```mojo ```` examples that import the same name and declare the
same names (`twice`, `said`), which one shared program could not compile
(redefinition), and
[`functional/readme_examples/module_mode`](functional/readme_examples/module_mode/BUCK)
three ```` ```mojo module ```` examples, each with its own `main` and all
declaring `struct Pair`, hidden lines before the first and the third fenced
inside a list item (so a fence's indent cannot cost it its mode: as a plain
example its struct would land in `main` and not compile): each marker is
exactly one PASS line per example.
[`functional/readme_examples/none`](functional/readme_examples/none/BUCK), a
README with no example, builds and its marker reads `NO EXAMPLE`, so nothing
was compiled or run. [`negative/readme_examples`](negative/readme_examples/raises/BUCK)
plants defects, each of which must fail naming its README line: an example
that raises (`GATED TEST FAILED: <target>:README.md:13`, and no failure
names the other example), one that does not compile (the compiler names
`readme_compile_error_6.mojo:9:11`: line 9 of the program is README line
9), a struct in a plain ```` ```mojo ```` example
([`struct_untagged`](negative/readme_examples/struct_untagged/BUCK): the mode
is the fence tag's alone, so the struct lands in `main`, where the compiler
refuses it, at `readme_struct_untagged_7.mojo:9:5`) and a `mojo skip` fence
(refused at `README.md:3`).
A README that ships (its library has a conda package, which installs it at
`share/doc/<name>/README.md`) refuses a relative link:
[`negative/readme_examples/relative_link`](negative/readme_examples/relative_link/BUCK)
fails naming `README.md:11`, and
[`functional/readme_examples/unshipped`](functional/readme_examples/unshipped/BUCK),
the same README in a library with `conda = False`, builds.
A BUCK file of several libraries says which one a README is about
(`readme`, [tools/build/mojo/readme.bzl](../mojo/readme.bzl)):
[`functional/readme_examples/owner`](functional/readme_examples/owner/BUCK)
declares `owner_base` (`readme = False`) and `owner` (`readme = True`, it
depends on `owner_base`) beside a README that imports `owner`; both build,
`owner`'s marker is a PASS line, and `owner_base` has no `[tests][readme]`.
[`negative/readme_examples/unowned`](negative/readme_examples/unowned/BUCK),
the same package without the keyword, fails: the README is attached to
`unowned_base` too, which does not reach `unowned` (the compiler names
`readme_unowned_base_6.mojo:7:10`, README line 7).
[`negative/readme_examples/readme_keyword`](negative/readme_examples/readme_keyword/BUCK)
fails loading, per `-c readme_keyword.case=`, for `readme = True` in a
package with no README.md and for a `readme` that is not True or False; those
refusals, and `owner_base` having no `[tests][readme]`, are the scenario
[`analysis_refusals_readme`](../selftest/analysis_refusals_readme.zig).

README examples that run with data (the library's `readme_data`,
[tools/build/mojo/README.md](../mojo/README.md#readme-examples)):
[`functional/readme_examples/data`](functional/readme_examples/data/BUCK)
lists `fixtures/listed.txt`, and its two inline examples each read it by its
path from the cell root and find `fixtures/unlisted.txt`, beside it in the
repository but not listed, absent; the target must build.
In the first package, `:not_listed` runs an example that opens
`fixtures/listed.txt` for a library that lists no data, and `:unlisted` one
that opens `fixtures/unlisted.txt` with only `fixtures/listed.txt` listed:
each builds only when its run fails (`mojo_readme_example_failure`). The
refusals of `readme_data` (with `readme = False`, without a README.md, and in
a package with a `mopm.toml`,
[`negative/readme_examples/readme_data_published`](negative/readme_examples/readme_data_published/BUCK))
are rows of [`analysis_refusals_readme`](../selftest/analysis_refusals_readme.zig).

```sh
./buck2 build tests//functional/readme_examples/...
./buck2 build tests//functional/readme_examples/data:not_listed tests//functional/readme_examples/data:unlisted   # build: each run failed
./buck2 build tests//negative/readme_examples/unowned:unowned_base   # must fail: readme_unowned_base_6.mojo:7
./buck2 test //tools/build/selftest:analysis_refusals_readme
./buck2 build tests//negative/readme_examples/raises:raises   # must fail: GATED TEST FAILED: ...:README.md:13
./buck2 build tests//negative/readme_examples/compile_error:compile_error   # must fail: readme_compile_error_6.mojo:9:11
./buck2 build tests//negative/readme_examples/struct_untagged:struct_untagged   # must fail: struct inside a function
./buck2 build tests//negative/readme_examples/relative_link:relative_link   # must fail: README.md:11: greet.mojo: a relative link
```
