-- `||` over a column, literals and NULL: NULL when either side is NULL, one CASE for a chain, and a literal beside a literal.
SELECT id, s || '!' AS bang, '<' || s || '>' AS wrapped, s || s AS twice, 'a' || 'b' AS lits, s || '-' || s AS chain, (s || '!') IS NULL AS is_null FROM nulls WHERE id < 300 ORDER BY id ASC NULLS LAST
