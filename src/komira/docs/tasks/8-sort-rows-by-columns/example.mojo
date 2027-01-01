from komira import col, scan_csv


def main() raises:
    # Cy has no score: the empty field reads as NULL.
    with open("scores.csv", "w") as f:
        f.write("name,team,score\nAna,red,9\nBo,blue,7\nCy,red,\nDi,blue,9\nEd,red,7\nFlo,blue,5\n")
    var scores = scan_csv("scores.csv")

    # sort lists the keys; descending and nulls_last hold for every key.
    # Here team, then score, both upwards, the NULL score last.
    print(scores.sort("team", "score", nulls_last=True).collect())

    # Every key downwards: team, then score. A NULL comes first unless
    # nulls_last says otherwise.
    print(scores.sort("team", "score", descending=True).collect())

    # One key downwards and another upwards: sort by a column that ranks the
    # first key from the top, rank("dense", descending=True), then drop it.
    # Team upwards, then score downwards with the NULL score last:
    var by_score = scores.with_columns(col("score").rank("dense", descending=True).alias("score_down"))
    print(by_score.sort("team", "score_down", nulls_last=True).select("name", "team", "score").collect())

    # Team downwards, then score upwards, then name. The rank works on text
    # too.
    var by_team = scores.with_columns(col("team").rank("dense", descending=True).alias("team_down"))
    print(by_team.sort("team_down", "score", "name", nulls_last=True).select("name", "team", "score").collect())
