"""A package with public names that have no docstring of their own."""

__all__ = ["Base", "Child", "VALUE", "helper", "silent"]

VALUE = 1


class Base:
    """A documented class."""

    def run(self):
        """Runs."""

    @property
    def size(self):
        return 0

    marker = 2


class Child(Base):
    def run(self):
        return None


def helper():
    """Helps."""


def silent():
    pass
