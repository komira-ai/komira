# data

A fixture of the README gate: the library lists `fixtures/listed.txt` in
`readme_data`, so every example runs with that file, staged at its path from
the cell root as a test's `test_data` is. `fixtures/unlisted.txt`, beside it
in the repository, is not listed, so no example's tree holds it.

<!-- mojo-hidden from std.testing import assert_equal, assert_false -->
```mojo
from std.pathlib import Path
from data import LISTED

assert_equal(Path(LISTED).read_text(), "listed bytes\n")
assert_false(Path("functional/readme_examples/data/fixtures/unlisted.txt").exists())
```

Each example runs in a tree of its own, and each tree holds the data:

<!-- mojo-hidden from std.testing import assert_equal -->
```mojo module
from std.pathlib import Path
from data import LISTED


def main() raises:
    assert_equal(Path(LISTED).read_text(), "listed bytes\n")
```
