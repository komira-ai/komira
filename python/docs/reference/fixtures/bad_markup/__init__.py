"""A package whose docstrings are all there, one of them markup Sphinx cannot read."""

__all__ = ["broken"]


def broken():
    """A docstring with *an emphasis that never ends.

    Then an indented line
        that is not a block Sphinx knows.
    """
