SELECT r.id, r.reading, r.level, b.id AS id_right, b.band, b.lo, b.hi FROM readings AS r, bands AS b WHERE r.level > b.lo AND r.level < b.hi
