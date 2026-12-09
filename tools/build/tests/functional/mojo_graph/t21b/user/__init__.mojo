# The one source of user_a, user_b and user_c (../BUCK), each over another `dep`.
from dep import *


def answer() -> Int:
    return 42
