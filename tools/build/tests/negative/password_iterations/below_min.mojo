# Must fail to compile: one below the lowest stored count verify reads
# (tests//negative/password_iterations/BUCK).
from password import MIN_STORED_ITERATIONS
from password.password_hash import _storable_iterations


def main():
    print(_storable_iterations[MIN_STORED_ITERATIONS - 1]())
