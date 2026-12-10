SELECT r.id, b.band FROM readings AS r, bands AS b WHERE r.reading BETWEEN b.lo AND b.hi
