SELECT r.id, r.reading, r.level, b.id AS id_right, b.band, b.lo, b.hi FROM no_readings AS r, bands AS b WHERE r.reading BETWEEN b.lo AND b.hi
