"""The `task_store` program: the object stores of the Mojo task examples
(`komira_objectstore_e2e.task_store`), started as
`task_store --root <absolute directory>`."""

from std.sys import argv, exit

from komira_objectstore_e2e.task_store import task_store_main


def main() raises:
    var raw = argv()
    var args = List[String]()
    for i in range(1, len(raw)):
        args.append(String(raw[i]))
    var status = task_store_main(args)
    if status != 0:
        exit(status)
