SELECT r.id AS id_x, r.reading, b.id AS id_y, b.band FROM readings AS r, no_bands AS b WHERE r.reading BETWEEN b.lo AND b.hi
