-- order: rows
-- epoch_ms of an untyped NULL takes the BIGINT overload and answers a NULL TIMESTAMP on every row
SELECT k, epoch_ms(NULL) AS ts FROM E
