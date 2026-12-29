# runs_on_cost

One request router ([app_router.mojo](app_router.mojo): `GET /healthz` and `GET /hello/:name`)
built two ways, to measure what compiling every place's runtime and request entry into one program
costs against a program built for one place:

- `one_place` ([one_place.mojo](one_place.mojo)): Cloud Run only, `GcpServerlessEntry` on
  `GcpCloudRunRuntime`.
- `every_place` ([every_place.mojo](every_place.mojo)): one `main` that reads
  `AWS_LAMBDA_RUNTIME_API` and `K_SERVICE` when it starts and serves the same router with the
  Lambda pump on `AwsLambdaRuntime`, with `GcpServerlessEntry`, or with an HTTP listener on
  `PerCoreAsyncRuntime` or `BlockingRuntime`. [place.mojo](place.mojo) runs its command
  line: it names the place from what the program reads at start and calls that place's server.
  [lambda_client.mojo](lambda_client.mojo) is the Runtime API client the Lambda pump needs, and
  [lambda_entry.mojo](lambda_entry.mojo) serves the router on Lambda.

Both are built at optimization level 3, `mojo_binary`'s default. The measurement asserts no size
or time and runs neither program. The programs' own code is held by
[test_runs_on_cost.mojo](test_runs_on_cost.mojo), with no socket: the router, the flags, each
program's command line (every_place's over a server that records which place it was asked to serve
and on which port), the Runtime API client over a scripted connector, and the Lambda arm end to
end:

```sh
./buck2 build //tests/runs_on_cost:one_place //tests/runs_on_cost:every_place
./buck2 test //tests/runs_on_cost:test_runs_on_cost
```

Run every command below from the repository root, with the build farm configured: each build's
summary line must read `local: 0`.

## Size

```sh
./buck2 build //tests/runs_on_cost:one_place //tests/runs_on_cost:every_place --show-full-output
stat -L -c %s <output path>
strip -o <scratch file> <output path> && stat -c %s <scratch file>
```

`--show-full-output` prints each program's output path. `stat -L` follows the `buck-out` link to
the file.

## Program compile time

A program's own `mojo_build` action is made new without making its libraries new: add a one-line
comment to its main file, build, and put the file back. Only that one action runs; the libraries
come from the cache.

```sh
echo "# cold build $i" >> tests/runs_on_cost/one_place.mojo
./buck2 build //tests/runs_on_cost:one_place --console simple
git checkout -- tests/runs_on_cost/one_place.mojo
./buck2 log what-ran --format json \
  | jq -r 'select(.identity | endswith("(mojo_build)")) | [.identity, .reproducer.executor, .duration] | @tsv'
```

Do the same for `every_place`, five times each with a different `$i`, and take the median. The
summary line of each build reads `remote: 1, local: 0`, and the executor of the `mojo_build` line
is `Re`. The duration is the action's time as the build saw it, the farm's queue included.

## Library closure

```sh
./buck2 uquery //tests/runs_on_cost:every_place --output-attribute deps
```

Walk the `deps` attribute from each program down (only `deps`: the libraries' tests are not part
of the program) and compare the two lists.

## Library precompile time

`-c komira.bench_salt=<value>` makes every action of the build new, so every library of a program
is precompiled again:

```sh
./buck2 build //tests/runs_on_cost:one_place -c komira.bench_salt=<value> --console simple
./buck2 log what-ran --format json \
  | jq -r 'select(.identity | endswith("(mojo_precompile)")) | [.identity, .duration] | @tsv'
```

A program compiles only against its libraries' gated packages, and a gated package waits for its
library's tests, so this build also builds and runs every test of every library in the closure.
That is far more work than the precompiles, and while it runs on a shared farm the queue, not the
compiler, sets each action's duration.
