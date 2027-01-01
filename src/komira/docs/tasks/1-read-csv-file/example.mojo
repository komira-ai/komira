from komira import scan_csv


def main() raises:
    # A small CSV file to read: an empty field reads as NULL.
    with open("people.csv", "w") as f:
        f.write("id,name,city,score\n1,Ana,Oslo,9.5\n2,Bo,Lima,7.0\n3,Cy,Oslo,\n")

    # scan_csv names the file and reads it when the frame is collected: the
    # column names come from the header line and the types from the rows.
    # The table's second line names each column's type.
    var people = scan_csv("people.csv")
    print(people.sort("id").collect())

    # Another delimiter: one ASCII character between fields, named by
    # separator.
    with open("people.tsv", "w") as f:
        f.write("id\tname\n1\tAna\n2\tBo\n")
    print(scan_csv("people.tsv", separator="\t").sort("id").collect())
