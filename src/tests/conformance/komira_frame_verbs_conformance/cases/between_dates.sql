-- order: query
-- df[df['d'].between(date, date)]: the rows whose date is in the range, ends kept; a NULL date is not kept.
SELECT id, d FROM days WHERE d BETWEEN DATE '2026-09-03' AND DATE '2026-09-07' ORDER BY id
