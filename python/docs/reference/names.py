"""Writes the names list of a built reference from Sphinx's own inventory.

    names.py --html <reference directory> --out <names.tsv>

`<reference directory>/objects.inv` is the inventory Sphinx writes (version
2: four header lines, then the zlib-compressed lines `name domain:role
priority location display name`, where a location ending in `$` stands for
the name). The output has one line per documented Python object (the `py`
domain: classes, exceptions, functions, methods, properties, data), `<qualified
name>TAB<url relative to the reference directory, with its #anchor>`, sorted by
name, each line ending in a newline. A file that is not a version-2 inventory
raises `ValueError`.
"""

import argparse
import re
import zlib

_HEADER = b"# Sphinx inventory version 2\n"
_LINE = re.compile(r"^(?P<name>.+?)\s+(?P<role>\S+)\s+(?P<priority>-?\d+)\s+(?P<location>\S*)\s+(?P<display>.*)$")


def parse(data):
    """The (name, url) pairs of the `py` domain in the inventory bytes `data`, sorted."""
    if not data.startswith(_HEADER):
        raise ValueError("objects.inv is not a Sphinx inventory of version 2")
    rest = data[len(_HEADER) :]
    for _ in range(3):
        _, _, rest = rest.partition(b"\n")
    pairs = set()
    for line in zlib.decompress(rest).decode("utf-8").splitlines():
        m = _LINE.match(line)
        if m is None or not m.group("role").startswith("py:"):
            continue
        name = m.group("name")
        location = m.group("location")
        if location.endswith("$"):
            location = location[:-1] + name
        pairs.add((name, location))
    return sorted(pairs)


def render(pairs):
    """The text of names.tsv for `pairs`."""
    return "".join("{}\t{}\n".format(name, url) for name, url in pairs)


def main(argv):
    parser = argparse.ArgumentParser(prog="names")
    parser.add_argument("--html", required=True)
    parser.add_argument("--out", required=True)
    opts = parser.parse_args(argv)
    with open(opts.html + "/objects.inv", "rb") as f:
        pairs = parse(f.read())
    with open(opts.out, "w", encoding="utf-8") as f:
        f.write(render(pairs))


if __name__ == "__main__":
    import sys

    main(sys.argv[1:])
