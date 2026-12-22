-- Each table of tables.sql as Parquet, the inputs of the frame's tests.
COPY dates TO 'dates.parquet' (FORMAT parquet);
COPY texts TO 'texts.parquet' (FORMAT parquet);
COPY bad TO 'bad.parquet' (FORMAT parquet);
COPY empty TO 'empty.parquet' (FORMAT parquet);
COPY empty_texts TO 'empty_texts.parquet' (FORMAT parquet);
