"""A package with a docstring Sphinx cannot read: the reference build of
python/docs/reference/build_reference.py must refuse it."""


def broken():
    """Summary.

    A paragraph with ``a literal that is never closed.
    """
    return 1


__all__ = ["broken"]
