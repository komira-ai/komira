# skill_links

The two checks of a skill that buildrules' `docs_site` does not make. A skill is a page written by hand, the `text` of
`[skill]` in a `docs.toml`, and `docs_site(skill = True)` assembles the bundle an agent installs from it (`:<name>_skill`,
`skillbundle assemble`) and renders the site with that bundle under `skills/` (`:<name>`). These checks hold the text to the
examples it links and the site to the bundle. For komira's skill, [python/docs/tasks/BUCK](../../../python/docs/tasks/BUCK) runs the first, beside the
examples it links, and [skills/komira/BUCK](../../../skills/komira/BUCK) the second.

## The rules

`defs.bzl` has two rules, each one action on a linux x86_64 execution platform that runs `skill_links`:

- **`skill_examples(name, text, text_display, repo, examples)`.** `text` is the skill's text (an exported file of the skill's
  package), `text_display` its path in the repository, `examples` the `doc_examples` targets it links (each a marker that
  exists only once its run passed, and the repository paths of its files), and `repo` what a link puts before a repository
  path. It depends on the examples' runs, so it is declared in their package: no target outside the Python surface may
  depend on a Python example's run (`//:python_closure`, tests/python_closure_allowlist.bzl). An example with no files is
  refused when the target is analysed: no link could name it.
- **`skill_in_dist(name, dist, bundle, skill)`.** `dist` is the site (`:<name>`), `bundle` the bundle (`:<name>_skill`) and
  `skill` the skill's name. Its output lists the files the two share.

## What is refused

`skill_links links --text FILE --display PATH --repo URL --example NAME=PATH... --out FILE` reads the links of the text outside
fenced blocks and code spans: inline links and images, reference definitions and autolinks. Each line of a refusal names the
text by `--display` and the line:

| refused | why |
|---|---|
| a link `<repo><path>` whose path is no file of an example | the link names nothing the build tests |
| a link that is neither `<repo><path>` nor an anchor of the page (`#...`) | a relative path leaves the package, and any other address is not checked |
| a URL written outside a link | no address escapes the check |
| an example none of whose files is linked | the list of examples and the text are kept in step both ways |

`skill_links in-dist --dist DIR --bundle DIR --skill NAME --out FILE` holds `DIR/skills` of the site to the bundle, by path:

| refused | why |
|---|---|
| `<skill>/SKILL.md` or `<skill>.tar.gz` not a file of the bundle | a site and a bundle that are the same but both lack the skill do not pass |
| a path in one of the two only | the site carries the bundle, no more and no less |
| a path that is a file in one and a directory in the other, or neither | the same |
| a file whose bytes differ | the site serves the bundle `skillbundle assemble` wrote |

Exit 0: no refusal, and `--out` written. Exit 1: a line for each refusal on stderr, and no `--out`. Exit 2: usage, an input
that cannot be read, or an `--out` that cannot be written.

## Tests

- **`:skill_links_unit`** (skill_links_test.zig): what a page links (inline links, images, reference definitions, autolinks,
  nothing in a fenced block or a code span, a fence closed only by its own kind, a bare URL once per line); every refusal of
  `links` and `in-dist` above with its exact line; and the command's exits, its usages, a text it cannot read, a directory it
  cannot open and an output it cannot write.
- **`:coverage`** and **`:coverage_floor`**: the line and branch coverage of skill_links.zig, held to coverage_floor.txt.
- **`//skills/komira:skill_one_byte_edit_fails`**: komira's skill as written passes, and with any one byte of any of its links
  changed, it is refused.
