# A program that uses the standard library's tasks: it imports
# KGEN_CompilerRT_AsyncRT_Execute, which the static runtime does not define.
from std.runtime._asyncrt import create_task


async def _one() -> Int:
    return 1


def main():
    var task = create_task(_one())
    print(task.wait())
