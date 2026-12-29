PIVOT read_csv('tickets.csv') ON priority USING count(*);
