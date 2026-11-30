"""The private module that defines the public names."""


class _Base:
    """A private base class."""

    def shared(self):
        """A method every frame has, defined on the private base."""
        return 1


class Frame(_Base, dict):
    """A table of rows."""

    #: The name of the default column.
    default = "x"

    def head(self, n=5):
        """The first `n` rows."""
        return n

    @property
    def width(self):
        """How many columns."""
        return 0

    @classmethod
    def empty(cls):
        """A frame of no rows."""
        return cls()

    @staticmethod
    def parse(text):
        """A frame read from `text`."""
        return text

    @property
    def str(self):
        """The frame's text methods."""
        return self

    def _private(self):
        return None


class Column:
    """One column of a frame."""

    @property
    def str(self):
        """The column's text methods."""
        return self

    def label(self, width: int) -> str:
        """The column's name, padded to `width`."""
        return ""


class KindError(Exception):
    """The kind of a value is not the one asked for."""


def make(rows):
    """A frame of `rows`."""
    return Frame()
