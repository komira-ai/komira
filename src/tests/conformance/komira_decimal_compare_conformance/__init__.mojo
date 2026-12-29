"""`komira_decimal_compare_conformance`: what the tests of DECIMAL column vs
literal comparisons share (`answers`), and the checks of the DECIMAL-to-DOUBLE
conversions, which need no engine (`double_conversion`).

Test-only. oracle/*.sql build the tables and the expected answers (BUCK runs
them, in the pinned DuckDB). The tests that ask the engine are two more
libraries: `decimal_compare_linked` loads the published libkomira, and
`decimal_compare_lowered` runs the engine in its own process.
"""
