# Refused, but with another message than its target expects (BUCK).


def main():
    comptime assert False, "mojo_compile_refusals negative: the message this fixture is refused with"
