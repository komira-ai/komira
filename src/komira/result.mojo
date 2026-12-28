"""`Result`: the answer of one query."""

from arrow.table import Table

from ._display import format_result


struct Result(Movable, Writable):
    """The answer of `LazyFrame.collect`: its rows, held as an arrow `Table`, and the
    text `print` writes.

    The text is made once, when the Result is made: the first 20 rows as a table
    (see the package README). A cell that cannot be printed does not lose the
    answer: the rows stay readable through `table()`, and the text is one
    line, `komira: the result could not be printed: <why>`. So `print(result)`
    cannot fail.
    """

    var _table: Table
    var _text: String

    def __init__(out self, var table: Table):
        """A Result over `table`, its text made now."""
        var text: String
        try:
            text = format_result(table)
        except e:
            text = String("komira: the result could not be printed: ") + String(e)
        self._table = table^
        self._text = text^

    def num_rows(self) -> Int:
        """The number of rows."""
        return self._table.num_rows()

    def num_columns(self) -> Int:
        """The number of columns."""
        return self._table.num_columns()

    def column_names(self) -> List[String]:
        """The column names, in order."""
        var names = List[String]()
        for i in range(self._table.num_columns()):
            names.append(self._table.schema().field_name(i))
        return names^

    def table(self) -> ref [self._table] Table:
        """The rows, lent: an arrow `Table` the Result keeps."""
        return self._table

    def write_to(self, mut writer: Some[Writer]):
        writer.write(self._text)
