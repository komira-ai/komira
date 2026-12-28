-- order: rows
-- trunc(v, d) over a TINYINT column, full rows: toward zero at the type's edges
SELECT k, trunc(v, -1) AS tm1, trunc(v, -2) AS tm2, trunc(v, 3) AS t3 FROM t_full
