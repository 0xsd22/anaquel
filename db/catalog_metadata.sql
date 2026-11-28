CREATE TABLE IF NOT EXISTS book_catalog_metadata (
  book TEXT PRIMARY KEY REFERENCES books(id),
  catalog_added_on TEXT, edition_on TEXT, primary_category_code TEXT,
  classification_type TEXT, classification_code TEXT, classification_label TEXT
);
CREATE TABLE IF NOT EXISTS book_publishers (
  book TEXT NOT NULL REFERENCES books(id), code TEXT NOT NULL, label TEXT,
  PRIMARY KEY (book,code)
);
CREATE TABLE IF NOT EXISTS book_categories (
  book TEXT NOT NULL REFERENCES books(id), code TEXT NOT NULL, label TEXT,
  PRIMARY KEY (book,code)
);
CREATE INDEX IF NOT EXISTS book_publishers_label ON book_publishers(lower(label),book);
CREATE INDEX IF NOT EXISTS book_publishers_code ON book_publishers(code,book);
CREATE INDEX IF NOT EXISTS book_categories_label ON book_categories(lower(label),book);
CREATE INDEX IF NOT EXISTS book_categories_code ON book_categories(code,book);
CREATE INDEX IF NOT EXISTS book_catalog_added ON book_catalog_metadata(catalog_added_on,book);
CREATE INDEX IF NOT EXISTS book_catalog_edition ON book_catalog_metadata(edition_on,book);

CREATE TABLE IF NOT EXISTS book_bibliography_state (
  book TEXT PRIMARY KEY REFERENCES books(id), version BIGINT NOT NULL,
  publishers_set INTEGER NOT NULL CHECK(publishers_set IN (0,1)),
  categories_set INTEGER NOT NULL CHECK(categories_set IN (0,1)),
  operator TEXT NOT NULL, location TEXT NOT NULL, changed_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS book_bibliography_values (
  book TEXT NOT NULL REFERENCES book_bibliography_state(book),
  field TEXT NOT NULL CHECK(field IN ('editoriales','materias')), code TEXT NOT NULL, label TEXT NOT NULL,
  PRIMARY KEY(book,field,code)
);
CREATE INDEX IF NOT EXISTS book_bibliography_lookup ON book_bibliography_values(field,label,book);
CREATE VIEW IF NOT EXISTS effective_book_publishers AS
  SELECT p.book,p.code,p.label FROM book_publishers p
  WHERE NOT EXISTS (SELECT 1 FROM book_bibliography_state s WHERE s.book=p.book AND s.publishers_set=1)
  UNION ALL SELECT book,code,label FROM book_bibliography_values WHERE field='editoriales';
CREATE VIEW IF NOT EXISTS effective_book_categories AS
  SELECT c.book,c.code,c.label FROM book_categories c
  WHERE NOT EXISTS (SELECT 1 FROM book_bibliography_state s WHERE s.book=c.book AND s.categories_set=1)
  UNION ALL SELECT book,code,label FROM book_bibliography_values WHERE field='materias';

CREATE TABLE IF NOT EXISTS book_genres (
  book TEXT PRIMARY KEY REFERENCES books(id), code TEXT NOT NULL, label TEXT NOT NULL,
  source TEXT NOT NULL CHECK(source IN ('materia','bne','edicion','inferido','por_revisar')),
  confidence REAL CHECK(confidence BETWEEN 0 AND 1)
);
CREATE INDEX IF NOT EXISTS book_genres_label ON book_genres(lower(label),book);
CREATE VIEW IF NOT EXISTS effective_book_reporting_categories AS
  SELECT g.book,g.code,g.label FROM book_genres g
  WHERE NOT EXISTS (SELECT 1 FROM book_bibliography_state s WHERE s.book=g.book AND s.categories_set=1)
  UNION ALL SELECT c.book,c.code,c.label FROM effective_book_categories c
  WHERE NOT EXISTS (SELECT 1 FROM book_genres g WHERE g.book=c.book)
     OR EXISTS (SELECT 1 FROM book_bibliography_state s WHERE s.book=c.book AND s.categories_set=1);

CREATE TABLE IF NOT EXISTS book_business_source (
  book TEXT PRIMARY KEY REFERENCES books(id), area TEXT NOT NULL CHECK(area IN ('libreria','papeleria','restaurante','sin_clasificar')),
  subcategory TEXT, rule TEXT NOT NULL, CHECK(area<>'sin_clasificar' OR subcategory IS NULL)
);
CREATE TABLE IF NOT EXISTS book_business_override (
  book TEXT PRIMARY KEY REFERENCES book_bibliography_state(book), area TEXT NOT NULL CHECK(area IN ('libreria','papeleria','restaurante','sin_clasificar')),
  subcategory TEXT, CHECK(area<>'sin_clasificar' OR subcategory IS NULL)
);
CREATE INDEX IF NOT EXISTS book_business_source_area ON book_business_source(area,subcategory,book);
CREATE INDEX IF NOT EXISTS book_business_override_area ON book_business_override(area,subcategory,book);
CREATE VIEW IF NOT EXISTS effective_book_business AS
  SELECT b.id AS book,COALESCE(o.area,s.area,'sin_clasificar') AS area,
    CASE WHEN o.book IS NOT NULL THEN o.subcategory ELSE s.subcategory END AS subcategory,
    CASE WHEN o.book IS NOT NULL THEN 'gerencia' WHEN s.area IS NOT NULL AND s.area<>'sin_clasificar' THEN 'archivo'
      ELSE 'sin_clasificar' END AS origin
  FROM books b LEFT JOIN book_business_override o ON o.book=b.id LEFT JOIN book_business_source s ON s.book=b.id;

CREATE TABLE IF NOT EXISTS book_distributors (
  book TEXT NOT NULL REFERENCES books(id), code TEXT NOT NULL, label TEXT,
  PRIMARY KEY(book,code)
);
CREATE INDEX IF NOT EXISTS book_distributors_code ON book_distributors(code,book);
CREATE INDEX IF NOT EXISTS book_distributors_label ON book_distributors(lower(label),book);
CREATE TABLE IF NOT EXISTS book_distributor_sources (
  book TEXT NOT NULL, code TEXT NOT NULL, location TEXT NOT NULL,
  from_primary INTEGER NOT NULL CHECK(from_primary IN (0,1)), from_relation INTEGER NOT NULL CHECK(from_relation IN (0,1)),
  CHECK(from_primary+from_relation>0), PRIMARY KEY(book,code,location),
  FOREIGN KEY(book,code) REFERENCES book_distributors(book,code)
);
CREATE TABLE IF NOT EXISTS book_distributor_state (
  book TEXT PRIMARY KEY REFERENCES book_bibliography_state(book)
);
CREATE TABLE IF NOT EXISTS book_distributor_values (
  book TEXT NOT NULL REFERENCES book_distributor_state(book), code TEXT NOT NULL, label TEXT NOT NULL,
  PRIMARY KEY(book,code)
);
CREATE INDEX IF NOT EXISTS book_distributor_values_label ON book_distributor_values(label,book);
CREATE VIEW IF NOT EXISTS effective_book_distributors AS
  SELECT d.book,d.code,COALESCE(d.label,'Distribuidor ' || d.code) AS label FROM book_distributors d
  WHERE NOT EXISTS(SELECT 1 FROM book_distributor_state s WHERE s.book=d.book)
  UNION ALL SELECT book,code,label FROM book_distributor_values;
