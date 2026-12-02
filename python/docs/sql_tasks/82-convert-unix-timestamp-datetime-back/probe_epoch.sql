-- The spelling komira does not serve yet: EXTRACT(epoch FROM ts) gives the
-- Unix seconds of a timestamp back (komira-ai/komira#2344).
SELECT EXTRACT(epoch FROM make_timestamp(1788220800000000)) AS unix_s;
