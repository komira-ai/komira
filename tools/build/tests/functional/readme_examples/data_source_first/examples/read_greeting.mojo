from std.pathlib import Path
from std.testing import assert_equal

from data_source_first import greeting_file


def main() raises:
    assert_equal(Path(greeting_file()).read_text(), "hello from the data\n")
