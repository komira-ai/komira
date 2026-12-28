# Adding a plan vocabulary member without conflicts

Status: design, not built. Counts about the tree were measured at main `437184291`. Counts about
open pull requests are a snapshot taken while main was at that commit. Anything else is marked
"inferred".

A pull request that adds one member to an enum of
[plan_vocabulary.proto](../../src/plan_proto/plan_vocabulary.proto) conflicts with every other
pull request that does the same, even when the two touch different enums. Two of them can also
take the same wire number without knowing it. This document decides how a contributor takes a
wire number that no other pull request is working on, and what has to change before such pull
requests stop conflicting.

What it does not cover:

- **The hand-written total.** `PLAN_WIRE_VOCABULARY_MEMBERS` is two lines in two files:
  `src/plan_wire/plan_wire_vocabulary.mojo` line 61, and the assertion in
  `src/plan_wire/tests/test_plan_wire_vocabulary.mojo` line 179.
  - Every member pull request edits both lines.
  - Two pull requests that each add the same number of members merge cleanly, to a wrong total.
    Two measured pairs did this. Only the welded test catches it.
  - A separate change makes the total no longer hand-written.
- **Other numbers.** Field numbers and `oneof` arm numbers of `plan.proto` race the same way. One
  measured pull request adds a `WirePlan` field. The claims below cover the vocabulary enums only.
- **Hand-written code.** Engine code, `plan_wire` code and golden fixtures that a member needs
  conflict like any hand-written code.

## What happens today

The measurement:

- The open pull requests whose diff adds a member to `plan_vocabulary.proto` were fetched into a
  clone: six of them, adding twelve members across four enums.
- Each of the 15 pairs was merged with `git merge-tree --write-tree --name-only`. All 15 fail.

Where the conflicts are:

- **The committed generated code.** In all 15 pairs, all seven generated files of the vocabulary
  conflict: `plan_vocabulary.mojo` and its six `_parts/plan_vocabulary_pNN.mojo`. That is 105
  files. In 99 of them, the only conflict is line 2: the input's sha256, which the generator
  ([header.rs](../../tools/build/proto-codegen/src/header.rs)) writes into every file and which
  any added member changes. The other 6 conflict because the generator packs declarations into
  parts by size, and an added member moves whole enums between parts.
- **The lock.** [buildrules.mojo.lock.bzl](../../src/plan_proto/buildrules.mojo.lock.bzl) lists
  every `.mojo` source of the package with its sha256, sorted by path, one line per file, once for
  each of three platforms.
  - It conflicts in all 15 pairs on the lines of the generated files.
  - In 7 pairs it also conflicts on the line of the ledger test that both pull requests edit.
    Five of those 7 pairs touch different enums. In those five, the ledger test itself merges
    cleanly; only its line in the lock conflicts.
- **The `.proto` text.** It conflicts in 2 of the 15 pairs. In both, the two pull requests added to
  the same enum and had taken the same numbers: 27 and 28 in `ExtractField`, and 15 and 16 in
  `StringFnN`. Each had taken "the next free number" on its own base. In the other 13 pairs the
  `.proto` merges cleanly.

So these pull requests land one at a time. After each one lands, every other one must merge main,
run `regen` and the lock sync, push, and wait for a whole new check. When two of them took the same
number, the second also renumbers its engine tag, its ledger rows, its `plan_wire` entry and its
goldens.

## The decision

1. **Generated code is not committed.** This is decided; see "Generated files" below. It removes
   every conflict of the generated files and of their lines in the lock.
2. **Open claims for wire numbers.** A number someone is working on, but that is not yet declared,
   is a file: `src/plan_proto/numbers/<Enum>/<number>`, holding the member's name.
   - The claim lands first, in a small pull request of its own.
   - The first claim to land wins. The second one to land is refused at merge, as an add/add
     conflict on the same path, and its author takes another number.
   - That refusal comes no earlier than today's `.proto` conflict or protoc's refusal of a
     duplicate number. A claim does not stop two open pull requests from choosing the same number.
     What it adds is that a claim already on main is visible to everyone who starts work after it,
     so it helps exactly when the claim lands before the work starts.
   - It is needed whatever happens to generated code, because the collision is in the `.proto`.
3. **Every declared number as a file.** Once claims exist, the declared values get files too, and
   the ledger tests read their rows from them.
   - That removes the ledger-test edit from a member pull request, and with it the ledger test's
     line in the lock, which conflicted in 5 of the 13 different-enum pairs.
4. **The result.** With all three, and with the total no longer hand-written:
   - a member pull request changes nothing in `src/plan_proto` but the `.proto` and its claim;
   - the 13 measured pairs on different enums no longer conflict there;
   - the 2 same-enum pairs still conflict in that enum's lines of the `.proto`. When their claims
     landed first, their numbers differ, and the fix is to keep both sides' lines. Nothing has to
     be renumbered.

## Numbers

### How a number is chosen today, and what guards it

A wire number is the engine tag plus one, as the header of `plan_vocabulary.proto` says.
`DTypeCode` is the exception: its codes are published as they are. The engine tag is a `comptime`
constant in engine code, such as `src/plan_expr/expr.mojo` for the expression enums and
`src/plan_ir/logical_plan.mojo` for `PlanTag`.

A contributor takes the highest number plus one. Design documents sometimes hand numbers out in
advance. [plan_models.md](plan_models.md) section 2.2.3 gives the window-assign node `PlanTag` 24,
and adds "if the specs before it change their numbers, these move with them".

The rules are in [optimized_plan.md](optimized_plan.md) section 9.2:

- never renumber;
- never reuse a number or a name;
- a value removed before any release could carry it is `reserved`, number and name.

Section 9.2 also says each new value comes under a new `format_version`. In practice, members are
added without a version bump. `PLAN_WIRE_FORMAT_VERSION` is 4
(`src/plan_wire/plan_wire_codec.mojo:711`), and it last changed for a deleted field, not for any
vocabulary member. This design changes neither the rule nor the practice.

What holds a number today, all inside one tree:

| What | Held by |
|---|---|
| each name maps to its number in the generated codec | the ledgers `tests/test_plan_enum_numbers_nodes.mojo` and `tests/test_plan_enum_numbers_functions.mojo`, written by hand in the same pull request |
| each declared value has a ledger row (names only) | `tests/test_plan_census_complete.mojo` |
| every `reserved` number and name | `tests/test_plan_reservations.mojo` |
| the Mojo vocabulary of `plan_wire` equals protoc's, name by name and number by number | `src/plan_wire/tests/test_plan_wire_vocabulary_names.mojo` |
| encoded plans keep their bytes | the golden byte fixtures of `src/plan_wire/tests`; a moved number changes the bytes of every golden that uses that member |
| one number per value within an enum | protoc, because no enum sets `allow_alias` |

Nothing compares a pull request with main or with a release, and the repository has no release
tags. Moving a member that has already landed is caught only if a golden covers that member, and
only if the author does not also rewrite the golden in the same pull request.

### The ways weighed

| | An open claim file per number | A reserved range per enum, one line per range in a shared file | A number derived from the name | A gate check that refuses a number another open pull request takes |
|---|---|---|---|---|
| Who hands the number out | the first claim to land; git refuses a second claim at the same path | a person, whenever a range fills up and must be widened | nobody | the gate |
| Two different claims | separate files, no conflict | two ranges that sort next to each other are adjacent lines, which git treats as a conflict | — | — |
| Stable and readable | yes | yes | no: a hash of the name can collide, and the number moves if the name or the formula changes | yes |
| Fits the engine | yes | no: `PlanTag` and `ExprTag` must stay dense (below), so a range leaves holes they cannot have | no: wire numbers must be permanent and small (the engine tag is a `UInt8`) | — |
| Can it work | yes | yes, with a person widening ranges | no | no: a build sees one tree; listing other open pull requests needs the network, which a hermetic check may not use |

**Choice: an open claim file per number.** It conflicts exactly when two claims take the same
number. A check can only see the tree the merge queue builds, which is main plus the pull request
([ci.md](../ci.md#the-merge-queue)), so the check below runs there.

### The claims and their check

- `src/plan_proto/numbers/<Enum>/<number>` holds one line: the member's name. `<Enum>` is the
  enum's name in the `.proto`, and `<number>` is the wire number in decimal.
- In slice 1 the directory holds open claims only, and a member's pull request deletes its claim.
  In slice 2 every declared value keeps its file, so the claim file simply stays once the value is
  declared.
- The files are staged by a glob in `src/plan_proto/BUCK`, so a claim changes no BUCK line. They
  are not `.mojo`, so the lock does not list them.
- A welded test of `plan_proto` reads the files and the `.proto`. It refuses a file:
  - whose name is declared under another number;
  - that sits on a `reserved` number;
  - in slice 1, whose number is declared at all.

  From slice 2 the test also refuses a declared value that has no file, or whose file holds
  another name.
- **`PlanTag` and `ExprTag` stay dense.**
  - Engine code walks every tag in `[0, PLAN_TAG_COUNT)`, skipping only the two retired ids
    (`plan_tag_is_retired`).
  - It walks every tag in `[0, EXPR_TAG_COUNT)` with no holes at all.
  - So in these two enums, the test also refuses a declared value above an open claim. The author
    of the higher number lands after the lower one, and the claims on main show which one that is.
  - The other enums already have holes. The membership check of `plan_wire_vocabulary.mojo` lists
    runs, such as `[(0, 14), (16, 25)]` for `ExtractField`.

### Taking a number

1. Take the highest number of the enum in the `.proto` or in `numbers/<Enum>/` on main, plus one.
   Add it as a claim file, in a pull request of its own. It changes one file, so it lands in one
   check.
2. Start the member's work once the claim has landed.
3. If git reports an add/add conflict on that path, the number is someone else's. Take the next
   one.

The claim step is advice, not enforced. A pull request that skips it can still declare a value
directly. If another pull request lands the same number first, the late one pays what it pays
today: it renumbers its engine tag, its ledger rows, its `plan_wire` entry and its goldens.

**Stale claims.** Anyone may delete a claim in their own pull request when no open pull request
declares it. The claim's commit names its author. This matters most in `PlanTag` and `ExprTag`, where
a stale claim blocks every later member of the enum. In the other enums, a stale claim only wastes
a number.

### Every declared number as a file (slice 2)

Seeding from main makes 367 files: every value other than the 33 `*_WIRE_UNSPECIFIED`, with
`DTypeCode`'s real code 0 included.

- The ledger rows of the 34 vocabulary enums are then read from these files. The byte checks
  against the generated codec stay; only where the rows come from changes.
- These rows stay in the ledgers: the `*_WIRE_UNSPECIFIED` rows, which never change; and the rows of
  enums outside the vocabulary, such as `AddressingStyleWire` of `bound_source.proto` and the enums
  of `plan.proto`.
- `tests/test_plan_census_complete.mojo` takes the files as well as the remaining ledger rows.

What it buys:

- a member pull request no longer edits a ledger test, so the ledger test's line in the lock stops
  changing;
- the files on main are a record of every number in use, written by hand in one place.

What it costs: moving a landed number becomes an edit of a one-line file instead of a ledger row.
Every legitimate change to `numbers/` adds or deletes a file, so a modified file stands out in
review. No check can refuse it, because a build cannot read main's history.

## Generated files

Generated code is not committed ([generated_sources.md](generated_sources.md)); a mopm package's still
is, until mopm takes a generated-source input. That input is its own design in the mopm repository. That
design covers mopm's unit graph and buildrules, and removes every committed generated Mojo tree
from this repository, `plan_proto`'s included. Once it lands, no generated file is part of any
pull request, so no generated file can conflict: that is all 105 generated files measured above,
and their lines in the lock.

Until then the files stay committed, and the generator writes `plan_proto` as a facade per `.proto`
file and two files per message or enum, `_decl` and `_next`, with no digest of the input in the
header (`one_declaration_per_file`, [tools/build/mojo/README.md](../../tools/build/mojo/README.md),
"Generated files under 1000 lines"). Two pull requests on different enums or messages then no longer
conflict in the generated files or in those files' lines in the lock, but for the cases below;
`tests//functional/plan_proto_merge:merge` holds that. The conflicts measured above are of the split
by size that came before it.

What still conflicts:

- Two pull requests that edit the same message or enum: in its `_decl` file and that file's lock
  line, and in the `.proto` when they edit the same lines.
- Two pull requests that add declarations next to each other in the order of the files, or one that
  adds a declaration next to one the other edits: in the `_next` file before the added one, or in
  the lock, where the lines are neighbours.
- Two pull requests that edit the same ledger test: in that test's lock line. Slice 2 removes this.

The fix is the same for each: merge the `.proto` files and the tests by hand, take main's
`generated/plan_proto/` and `buildrules.mojo.lock.bzl`, regenerate, and run `buildrules mojo sync`.

## What a pull request that adds one member looks like

Once all of this has landed, in `src/plan_proto` it touches only:

```text
src/plan_proto/plan_vocabulary.proto     one new line
src/plan_proto/numbers/StringFnN/15      the claim: deleted in slice 1, kept from slice 2 on
```

Engine code, `plan_wire` code and goldens come on top.

**The merge, shown with git.** A shallow clone of main got one commit with four claims:
`StringFnN` 15 and 16, `StringFn` 20, and `AggFn` 39. Branches were made from it. Each declares a
claimed value in the `.proto` and deletes its claim, which is the slice 1 form. The generated files
were left out; how they merge is in "Generated files" above.

| Branch | Does |
|---|---|
| `string-fn-n-15` | declares `StringFnN` `STRFNN_EXAMPLE_A = 15` |
| `string-fn-20` | declares `StringFn` `STRFN_EXAMPLE_B = 20` |
| `agg-fn-39` | declares `AggFn` `AGG_EXAMPLE_E = 39` |
| `string-fn-n-16` | declares `StringFnN` `STRFNN_EXAMPLE_C = 16`: the same enum as `string-fn-n-15` |
| `claim-17-first`, `claim-17-second` | each claims `StringFnN` 17, with different names |

```text
$ git diff --stat base string-fn-n-15
 src/plan_proto/numbers/StringFnN/15  | 1 -
 src/plan_proto/plan_vocabulary.proto | 1 +
 2 files changed, 1 insertion(+), 1 deletion(-)

$ git merge-tree --write-tree --name-only string-fn-n-15 string-fn-20    # exit 0
$ git merge-tree --write-tree --name-only string-fn-n-15 agg-fn-39       # exit 0
$ git merge-tree --write-tree --name-only string-fn-20 agg-fn-39         # exit 0

$ git merge-tree --write-tree --name-only string-fn-n-15 string-fn-n-16  # exit 1
src/plan_proto/plan_vocabulary.proto

$ git merge-tree --write-tree --name-only claim-17-first claim-17-second  # exit 1
src/plan_proto/numbers/StringFnN/17
CONFLICT (add/add): Merge conflict in src/plan_proto/numbers/StringFnN/17
```

The six measured pull requests agree with this: their `.proto` text merged cleanly in all 13
different-enum pairs.

The same-enum pair still conflicts. The second to land takes both sides' lines in number order.
Its claim gave it a different number, so nothing has to be renumbered.

## Order of work

1. **Open claims.** This slice changes:
   - the `numbers/` directory, which starts empty, with its glob in `src/plan_proto/BUCK`;
   - the welded test of the claims;
   - the steps of "Taking a number", in `src/plan_proto/README.md`.

   It changes no ledger and no generated file, and waits on nothing. Had claims landed before the
   work, it would have prevented both measured number collisions.
2. **Every declared number as a file.** This slice changes:
   - the 367 seeded files;
   - the test's slice 2 rules;
   - the ledger tests, which read the files;
   - `tests/test_plan_census_complete.mojo`.

   It removes the ledger test's line in the lock from member pull requests.
3. **Outside this document:**
   - the mopm design that stops committing generated code (the conflicts of the generated files are
     already gone, see "Generated files");
   - the change that makes the `plan_wire` total no longer hand-written.

Member pull requests on different enums merge cleanly in `src/plan_proto` once slice 2 and the
change of the total have landed.
