CREATE TABLE IF NOT EXISTS opening_age_parts (
 movement TEXT NOT NULL REFERENCES movements(id),
 position INTEGER NOT NULL CHECK(position>=0),
 quantity BIGINT NOT NULL CHECK(quantity>0),
 received_day TEXT,
 source_movement TEXT,
 supplier_receipt TEXT,
 PRIMARY KEY(movement,position),
 CHECK((received_day IS NULL AND source_movement IS NULL AND supplier_receipt IS NULL) OR
       (received_day IS NOT NULL AND length(received_day)=10 AND source_movement IS NOT NULL AND supplier_receipt IS NOT NULL))
);
