# A table the build settings check must refuse

Each row below but the first has one fault; the table also has no row for
`build <file.mojo>`, `test` or `macos`.

| command | os | `[build] runs-on` | `[build] host` | `--runs-on` | `--host` | result |
|---|---|---|---|---|---|---|
| build | linux | | | | | none |
| build | linux | `"aws-lambda"` | | | | `-D MOPM_RUNS_ON=cloud-run` |
| build | linux | | | `machine` | | refused: `--runs-on machine: runs-on = "machine" needs a host` |
| build | linux | | | `cloud-run` | `-D MOPM_RUNS_ON=cloud-run` |
| run | linux | `"cloud-run"` | | | | `-D MOPM_RUNS_ON=cloud-run` |
| deploy | linux | | | | | none |
| build | windows | | | | | none |
