# data_source_first

A fixture of the README gate: a source-first README whose example runs with
data. The library's `readme_data` stages `fixtures/greeting.txt` at
`greeting.txt`, and the example opens it by that name:

<!-- include examples/read_greeting.mojo -->
```mojo
from std.pathlib import Path
from std.testing import assert_equal

from data_source_first import greeting_file


def main() raises:
    assert_equal(Path(greeting_file()).read_text(), "hello from the data\n")
```
