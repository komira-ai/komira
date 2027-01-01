import komira
from komira import col, scan_ndjson


def main() raises:
    # A JSON Lines file: one flat object per line. A key a record lacks reads
    # as NULL.
    with open("people.jsonl", "w") as f:
        f.write('{"id":1,"name":"ana","score":9.5}\n{"id":2,"name":"bo","score":7.0}\n{"id":3,"name":"cy"}\n')

    # scan_ndjson reads the file as a frame: the column names and types come
    # from the file, and collect() runs it.
    var people = scan_ndjson("people.jsonl")
    print(people.sort("id").collect())

    # A frame from a file is queried like any other.
    print(
        people.select(
            komira.len().alias("n"), col("score").count().alias("scored"), col("score").max().alias("best")
        ).collect()
    )
    print(people.filter(col("score").is_null()).select("name").collect())

    # A file that is one JSON array of records, as pandas read_json reads by
    # default, reads through scan_ndjson the same way.
    with open("records.json", "w") as f:
        f.write('[\n {"id":1,"name":"ana","score":9.5},\n {"id":2,"name":"bo","score":7.0},\n {"id":3,"name":"cy"}\n]\n')
    print(scan_ndjson("records.json").sort("id").collect())
