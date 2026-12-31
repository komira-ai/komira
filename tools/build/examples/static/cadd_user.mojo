# C reached through a Mojo package: //tools/build/examples/cshim:cadd calls
# komira_example_add, which its C library (cshim:add) defines. In a static
# program that library is compiled for musl and linked into the one file.
from cadd import add


def main():
    print("2 + 3 =", add(2, 3))
