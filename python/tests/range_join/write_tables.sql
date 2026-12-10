-- The tables of tables.sql as the Parquet files the frame tests read.
COPY readings TO 'readings.parquet' (FORMAT parquet);
COPY bands TO 'bands.parquet' (FORMAT parquet);
COPY no_readings TO 'no_readings.parquet' (FORMAT parquet);
COPY no_bands TO 'no_bands.parquet' (FORMAT parquet);
