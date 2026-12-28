# Imports the stand-in engine, as a test that compares the loaded library with
# the engine in its own process does. Only analysed, never built.
from fix_engine.run import run_in_process
from std.testing import TestSuite


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
