-- order: rows
-- trunc(v, d) over a SMALLINT column, full rows: toward zero at the type's edges
SELECT k, trunc(v, -1) AS tm1, trunc(v, -4) AS tm4, trunc(v, 3) AS t3 FROM t_full
