PIVOT read_csv('scores.csv') ON quarter USING max(score);
