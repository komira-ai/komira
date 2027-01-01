from komira import scan_csv


def main() raises:
    with open("scores.csv", "w") as f:
        f.write("id,name,score\n1,Ana,72\n2,Bo,95\n3,Cy,60\n4,Di,88\n5,Ed,79\n6,Flo,91\n")
    var scores = scan_csv("scores.csv")

    # The first N rows: sort, then head(n). Without the sort, head returns
    # some n rows, not the first ones.
    print(scores.sort("id").head(2).collect())

    # The top 3 scores: a descending sort turns first into last.
    print(scores.sort("score", descending=True).head(3).collect())

    # The last 2 rows by id: sort downwards, take 2, then sort upwards again
    # to list them in their own order.
    print(scores.sort("id", descending=True).head(2).sort("id").collect())

    # head() with no count takes 5; a count past the end takes every row.
    print(scores.sort("id").head().collect().num_rows(), scores.head(100).collect().num_rows())

    # A negative count is refused when the frame runs.
    try:
        print(scores.head(-1).collect())
    except e:
        print(e)
