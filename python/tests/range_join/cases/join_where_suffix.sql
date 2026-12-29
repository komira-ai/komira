SELECT r.id, r.reading, r.level, b.id AS id_band, b.band, b.lo, b.hi FROM readings AS r, bands AS b WHERE r.reading BETWEEN b.lo AND b.hi AND r.id <> b.id
