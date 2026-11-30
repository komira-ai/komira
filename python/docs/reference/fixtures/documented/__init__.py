"""A package whose every public name is documented: the reference builds."""

from ._impl import Column, Frame, KindError, make

__all__ = ["Column", "Frame", "KindError", "LIMIT", "make"]

#: How many rows a frame holds at most.
LIMIT = 10
