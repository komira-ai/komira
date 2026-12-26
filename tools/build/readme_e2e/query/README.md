# readme_e2e_cases_check

The twin of [`cases.bxl:run`](../cases.bxl), for the part of it the unconfigured graph shows. It reads a
`buildrules uquery` of the graph instead of Buck2's analysis, as the other twins do (see
[side_by_side](../../side_by_side/README.md)).

```sh
readme_e2e_cases_check queries --data <file>
readme_e2e_cases_check answer --data <file> --query taken=<file>
```

## What it answers

`_staged_cases` judges the real `STAGED` table and the real `//release/staged_set:taken` with
`_staged_findings`. The twin holds three of that function's four findings, with their exact texts:

- `stage` names `//release/staged_set:taken`;
- `assembled` names `//release/readme_e2e:staged`;
- the direct deps of `komira//release/staged_set:taken` hold `komira//release/staged_set:set`.

`STAGED` comes in the data file as `staged<TAB><key><TAB><value>` rows; a key with no row reads as
Starlark's `None`. The one query, `taken` (cell `komira`, attributes `buck.type` and `buck.deps`),
is `komira//release/staged_set:taken`.

Accepted: `readme_e2e cases: all passed`. Refused (exit 3): `N case(s) failed:`, then each finding on
a line indented by two spaces; the first line is the one the script's `fail()` shows.

## What stays with the script

- The table cases (`_cases`, `_staged_fixture_cases`): they test Starlark functions over constants,
  and no graph is involved.
- The actions of `:taken` (`aquery`) and its default outputs (`analysis`): the graph holds neither.
