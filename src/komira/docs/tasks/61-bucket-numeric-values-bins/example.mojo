import komira
from komira import col, scan_csv, when


def main() raises:
    with open("scores.csv", "w") as f:
        f.write("id,score\n1,95\n2,72\n3,58\n4,88\n5,41\n6,79\n7,100\n")
    var scores = scan_csv("scores.csv")

    # Bins of your own edges: when / then / otherwise, the highest edge
    # first. Each bin holds its lower edge and not its upper one: 70 to 89 is
    # a B.
    var score = col("score")
    var grade = when(score >= 90).then("A").when(score >= 70).then("B").otherwise("C")
    print(scores.with_columns(grade.alias("grade")).sort("id").collect())

    # Bins of equal width, here 20: score // 20 * 20 is the lower edge of the
    # score's bin, and score - score % 20 is the same edge.
    var binned = scores.with_columns((score // 20 * 20).alias("lo"), (score - score % 20).alias("same"))
    print(binned.sort("id").collect())

    # Count the rows of each bin, and label it with its range of scores.
    var counts = binned.group_by("lo").agg(komira.len().alias("n"))
    var label = col("lo").cast("string") + "-" + (col("lo") + 19).cast("string")
    print(counts.with_columns(label.alias("range")).sort("lo").collect())
