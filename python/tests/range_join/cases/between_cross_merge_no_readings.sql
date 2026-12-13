SELECT r.id AS id_x, r.reading, b.id AS id_y, b.band FROM no_readings AS r, bands AS b WHERE r.reading BETWEEN b.lo AND b.hi
