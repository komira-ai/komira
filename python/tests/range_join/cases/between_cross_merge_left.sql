SELECT r.id AS id_x, r.reading, b.id AS id_y, b.band FROM readings AS r, bands AS b WHERE r.reading >= b.lo AND r.reading < b.hi
