from komira import col, scan_csv, scan_ndjson


def main() raises:
    # ISO text (YYYY-MM-DD) in a CSV file reads as a date column. Any other
    # layout, here MM/DD/YYYY, reads as text.
    with open("orders.csv", "w") as f:
        f.write("id,ordered,shipped\n1,2026-09-15,09/18/2026\n2,2026-10-01,10/20/2026\n3,2026-12-30,01/04/2027\n")
    var orders = scan_csv("orders.csv")

    # str.to_date(format) reads text by a format of % directives; with_columns
    # puts the date in place of the text. A date less a date is a duration,
    # and dt.total_days() counts its days.
    var parsed = orders.with_columns(col("shipped").str.to_date("%m/%d/%Y"))
    var timed = parsed.select(col("id"), (col("shipped") - col("ordered")).dt.total_days().alias("days"))
    print(timed.sort("id").collect())

    # The day count, once it is a column, filters as any number does: the
    # orders that took more than a week to ship.
    print(timed.filter(col("days") > 7).sort("id").collect())

    # A JSON string is text too: str.to_date() with no format reads ISO 8601.
    # A text that is not a date fails the query; with strict=False it is NULL.
    with open("events.ndjson", "w") as f:
        f.write('{"id":1,"day":"2026-11-04"}\n{"id":2,"day":"2026-11-31"}\n{"id":3,"day":"soon"}\n')
    var events = scan_ndjson("events.ndjson").with_columns(col("day").str.to_date(strict=False))
    print(events.select(col("id"), col("day").is_null().alias("not_a_date")).sort("id").collect())
