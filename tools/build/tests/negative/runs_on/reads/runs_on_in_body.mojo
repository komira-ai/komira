from std.sys.defines import get_defined_string


def pool_size() -> Int:
    comptime runs_on = get_defined_string["MOPM_RUNS_ON", ""]()
    return 1 if runs_on == "aws-lambda" else 8
