-- order: rows
-- round(v, d) over a DECIMAL(12,2) column, full rows: halves away from zero, a count past the scale, negative counts and one past the precision
SELECT k, round(v, 1) AS r1, round(v, 4) AS r4, round(v, -1) AS rm1, round(v, -2) AS rm2, round(v, -12) AS rm12 FROM t_full
