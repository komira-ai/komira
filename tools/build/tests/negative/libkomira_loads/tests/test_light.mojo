# Imports nothing of the engine; the words `import fix_engine` in this comment
# are not an import. Only analysed, never built.
from std.testing import TestSuite


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
