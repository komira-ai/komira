# Must fail to compile: one above the highest stored count verify reads
# (tests//negative/password_iterations/BUCK).
from password import MAX_STORED_ITERATIONS
from password.password_hash import _storable_iterations


def main():
    print(_storable_iterations[MAX_STORED_ITERATIONS + 1]())
