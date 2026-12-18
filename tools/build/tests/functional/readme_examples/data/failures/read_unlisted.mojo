from std.pathlib import Path


def main() raises:
    print(Path("functional/readme_examples/data/fixtures/unlisted.txt").read_text())
