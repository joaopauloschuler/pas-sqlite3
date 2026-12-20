-- Use a fresh directory for each shell.
.open bookshop.db
.mode column
.headers on
PRAGMA foreign_keys = ON;

.print '1. The Night Shelf opens'
CREATE TABLE authors(
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL UNIQUE
);
CREATE TABLE books(
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  author INTEGER NOT NULL REFERENCES authors(id),
  usd INTEGER NOT NULL CHECK(usd > 0)
);
CREATE TABLE sales(
  id INTEGER PRIMARY KEY,
  book INTEGER NOT NULL REFERENCES books(id),
  qty INTEGER NOT NULL CHECK(qty > 0)
);
.tables
.schema

INSERT INTO authors VALUES
  (1,'Eva Vale'), (2,'Ivo Sol'), (3,'Mia Ray');
INSERT INTO books VALUES
  (1,'North Star',1,12), (2,'Blue Hour',1,18),
  (3,'Tiny Moons',2,9),  (4,'Red Comet',2,14),
  (5,'Last Orbit',3,20);
INSERT INTO sales VALUES
  (1,1,2), (2,3,4), (3,1,1), (4,2,2), (5,4,3);

.print '2. Two picks under $15'
SELECT title, usd FROM books
WHERE usd < 15 ORDER BY usd, id LIMIT 2;

.print '3. Revenue by author'
SELECT a.name, sum(s.qty * b.usd) AS revenue
FROM sales s
JOIN books b ON b.id = s.book
JOIN authors a ON a.id = b.author
GROUP BY a.id ORDER BY revenue DESC, a.id;

.print '4. Bestsellers by copies sold'
WITH totals AS (
  SELECT book, sum(qty) AS copies
  FROM sales GROUP BY book
)
SELECT rank() OVER (ORDER BY copies DESC) AS pos,
       title, copies
FROM totals JOIN books ON id = book
ORDER BY pos, title;

.print '5. Promote the unsold title online'
SELECT json_object('title',title,'usd',usd) AS ad
FROM books
WHERE id NOT IN (SELECT book FROM sales)
ORDER BY id;

.print '6. Price lookup before and after indexing'
EXPLAIN QUERY PLAN
SELECT title FROM books WHERE usd < 15;
CREATE INDEX by_price ON books(usd);
EXPLAIN QUERY PLAN
SELECT title FROM books WHERE usd < 15;

.print '7. First sale for Last Orbit'
BEGIN;
INSERT INTO sales VALUES (6,5,1);
SAVEPOINT receipt;
UPDATE sales SET qty = 99 WHERE id = 6;
SELECT * FROM sales WHERE id = 6;
ROLLBACK TO receipt;
RELEASE receipt;
COMMIT;
SELECT * FROM sales WHERE id = 6;

.print '8. Undo an accidental deletion'
BEGIN;
DELETE FROM sales;
SELECT count(*) AS receipts FROM sales;
ROLLBACK;
SELECT count(*) AS receipts FROM sales;

.print '9. Reject zero copies, then retry'
.bail off
INSERT INTO sales VALUES (7,5,0);
INSERT INTO sales VALUES (7,5,2);
SELECT * FROM sales WHERE book = 5 ORDER BY id;

.print '10. Reopen for the closing totals'
.open bookshop.db
SELECT count(*) AS receipts, sum(qty) AS copies,
       sum(qty * usd) AS revenue
FROM sales s JOIN books b ON b.id = s.book;
PRAGMA integrity_check;
PRAGMA foreign_key_check;
