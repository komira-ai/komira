SELECT r.id, r.reading, r.level, b.id AS id_right, b.band, b.lo, b.hi FROM readings AS r, no_bands AS b WHERE r.reading BETWEEN b.lo AND b.hi
