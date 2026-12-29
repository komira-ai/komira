PIVOT read_csv('sales.csv') ON product USING sum(amount);
