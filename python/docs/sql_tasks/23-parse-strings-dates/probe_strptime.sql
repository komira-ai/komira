-- The form komira does not have yet: parsing text with a format string,
-- with strptime (komira-ai/komira#2366).
SELECT strptime('09/15/2026', '%m/%d/%Y') AS shipped;
