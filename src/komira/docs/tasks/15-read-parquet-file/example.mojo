import komira
from komira import files, scan_csv, scan_parquet


def main() raises:
    # A small Parquet file to read, written from CSV text. Cy's score is
    # empty, so the file holds a null there.
    with open("people.csv", "w") as f:
        f.write("id,name,score\n3,Cy,\n1,Ana,9.5\n2,Bo,7.0\n")
    scan_csv("people.csv").sink_parquet("people.parquet")

    # scan_parquet starts a lazy frame over the file: the names and types come
    # from the file's footer, and collect() reads the rows.
    var people = scan_parquet("people.parquet")
    print(people.sort("id").collect())

    # Choose columns with select; komira.len() counts the rows.
    print(people.select("name").sort("name").collect())
    print(people.select(komira.len().alias("n")).collect())

    # A files() source reads the same file.
    print(scan_parquet(files("people.parquet")).select("id", "score").sort("id").collect())
