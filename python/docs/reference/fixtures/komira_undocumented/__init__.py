"""A package whose public names have gaps: the check of
python/docs/reference/check_docstrings.py must name each one."""

COUNT = 3


class Documented:
    """A class with a docstring, one documented method, and two public members without."""

    def method(self):
        """Documented."""
        return 1

    def undocumented_method(self):
        return 2

    @property
    def undocumented_property(self):
        return 3

    def _private(self):
        return 4


class Gap:
    pass


def documented():
    """Documented."""
    return 5


def gap():
    return 6


__all__ = ["COUNT", "Documented", "Gap", "documented", "gap"]
