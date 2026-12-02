COPY (SELECT 'Bo' AS name, 'N/A' AS city) TO 'contacts.csv' (FORMAT csv, HEADER true);
SELECT name, NULLIF(city, 'N/A') AS city FROM read_csv('contacts.csv');
