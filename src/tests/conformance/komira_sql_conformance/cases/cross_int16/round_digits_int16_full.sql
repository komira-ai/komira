-- order: rows
-- round(v, d) and trunc(v, d) over a SMALLINT column, the rows whose rounded value still fits the type
SELECT k, round(v, -1) AS rm1, round(v, 2) AS r2, trunc(v, -1) AS tm1 FROM t_full WHERE k BETWEEN 1 AND 3
