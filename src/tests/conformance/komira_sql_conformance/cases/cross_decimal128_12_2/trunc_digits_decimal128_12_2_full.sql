-- order: rows
-- trunc(v, d) over a DECIMAL(12,2) column, full rows: toward zero at a positive count, a count past the scale, a negative count and one past the precision
SELECT k, trunc(v, 1) AS t1, trunc(v, 4) AS t4, trunc(v, -1) AS tm1, trunc(v, -12) AS tm12 FROM t_full
