# A day at the Night Shelf with two SQLite shells

Run the same bookshop in two terminals. Use the original SQLite 3.53.0 C
shell on the left and the Free Pascal port on the right. Each starts with
an empty shop. At closing time, each shell will read the other's database
and you'll compare the two files byte for byte.

Allow **about 10 minutes** after setup if you paste one step at a time.
The comparison covers the commands and data in [cli-demo.sql](cli-demo.sql).
The [editable video project](video/README.md) replays both runs side by side.

## Build and check the shells

Start two Bash terminals in the repository root, each at least **72 columns**
wide. These instructions assume x86-64 Linux, standard GNU command-line
tools and the upstream 3.53.0 executable at `../sqlite3/sqlite3`.

If you need to build `bin/passqlite3`, use Free Pascal 3.2.2 or newer
with the C and zlib development libraries. Run this focused build in the
left terminal.

```bash
mkdir -p bin
fpc -B -O3 -Fusrc -Fusrc/tests -Fisrc -FEbin -FUbin -Flsrc \
  -k-lm -k-lz src/passqlite3shell.pas -opassqlite3
```

In the left terminal, check that both version lines start with `3.53.0`
and run the [verifier](verify-cli-demo.sh) with its default executable paths.

```bash
unset SQLITE3_C SQLITE3_PASCAL
../sqlite3/sqlite3 -noinit -version
bin/passqlite3 -noinit -version
./demo/verify-cli-demo.sh --keep
```

Look for these lines in the preflight report.

```text
c/demo                    exit 1 (expected 1)
pascal/demo               exit 1 (expected 1)
Comparing entire database files
c-reader/read-pascal      exit 0 (expected 0)
pascal-reader/read-c      exit 0 (expected 0)
PASS  CLI output, diagnostics, database bytes and cross-reads match.
      7 receipts, 15 copies, $210 revenue. Integrity checks passed.
```

The verifier exits **0** on success. Each batch encounters one deliberate
constraint error in step 9. Both read-only checks must succeed. With
`--keep`, the verifier prints a separate directory containing the databases
and logs, including `c/demo.stderr` and `pascal/demo.stderr`. Omit `--keep`
to discard those files on success.

## Start two fresh shops

**Left terminal · C** — Run this in Bash. It prints a `work=` assignment
just before SQLite starts. Copy that entire line for the right terminal.

```bash
export LC_ALL=C TERM=dumb INPUTRC=/dev/null
c=$(realpath -e ../sqlite3/sqlite3)
pascal=$(realpath -e bin/passqlite3)
work=$(mktemp -d /tmp/night-shelf.XXXXXXXX) &&
  mkdir "$work/c" "$work/pascal" &&
  cp demo/cli-demo.sql "$work/" &&
  printf 'work=%s\n' "$work" &&
  (cd "$work/c" && "$c" -noinit :memory:)
```

**Right terminal · Pascal** — Paste the copied `work=` line in Bash and
press Enter. Then run the following block.

```bash
export LC_ALL=C TERM=dumb INPUTRC=/dev/null
pascal=$(realpath -e bin/passqlite3)
(cd "$work/pascal" && "$pascal" -noinit :memory:)
```

Each shell starts with plain terminal input and skips its startup file.
Both should show this greeting and wait at the same prompt.

```text
SQLite version 3.53.0 2026-04-09 11:41:38
Enter ".help" for usage hints.
sqlite>
```

Each `.open bookshop.db` uses that shell's own directory. **For every
replay, repeat the setup above to get a new workspace.** The copy of the
script in the parent directory is for the [optional file run](#optional-file-run).

## Run the shop

Enter each SQL block in **both** terminals, one line per prompt or one
block per paste. Include the opening comment. If the last command of a
paste is still waiting at the prompt, press Enter to run it.

Submit **one empty line between consecutive SQL blocks**, including
between steps. You should see a single `sqlite>` line with nothing after
it in each gap. This preserves all 99 lines of the script and puts the
intentional error on line 89.

SQLite supplies the `sqlite>`, `...>` and `(x1...>` prompts. The expected
output below omits the prompts and your input. Compare the results before
moving on.

### 1. Open the shop and stock the shelves · 0:00–2:00

Switch from memory to a new file, set up column headings and enable
foreign keys. These first five lines produce no output.

```sql
-- Use a fresh directory for each shell.
.open bookshop.db
.mode column
.headers on
PRAGMA foreign_keys = ON;
```

After the empty line, create the tables. Follow the links from each sale
to a book and from each book to an author in the printed schema.

```sql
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
```

**Expected output**

```text
1. The Night Shelf opens
 name
-------
authors
books
sales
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
```

Add three authors, five titles and five receipts. These inserts are silent.

```sql
INSERT INTO authors VALUES
  (1,'Eva Vale'), (2,'Ivo Sol'), (3,'Mia Ray');
INSERT INTO books VALUES
  (1,'North Star',1,12), (2,'Blue Hour',1,18),
  (3,'Tiny Moons',2,9),  (4,'Red Comet',2,14),
  (5,'Last Orbit',3,20);
INSERT INTO sales VALUES
  (1,1,2), (2,3,4), (3,1,1), (4,2,2), (5,4,3);
```

### 2. Recommend two books under $15 · 2:00–2:30

Three titles qualify. Sorting by price before applying the limit picks
the two cheapest.

```sql
.print '2. Two picks under $15'
SELECT title, usd FROM books
WHERE usd < 15 ORDER BY usd, id LIMIT 2;
```

**Expected output**

```text
2. Two picks under $15
  title     usd
----------  ---
Tiny Moons    9
North Star   12
```

### 3. Count revenue by author · 2:30–3:15

The joins bring together copies sold, price and author. Mia Ray has
yet to sell a book, so only two authors appear.

```sql
.print '3. Revenue by author'
SELECT a.name, sum(s.qty * b.usd) AS revenue
FROM sales s
JOIN books b ON b.id = s.book
JOIN authors a ON a.id = b.author
GROUP BY a.id ORDER BY revenue DESC, a.id;
```

**Expected output**

```text
3. Revenue by author
  name    revenue
--------  -------
Ivo Sol        78
Eva Vale       72
```

### 4. Rank the bestsellers · 3:15–4:00

Watch how `rank()` handles the tie at three copies. Two books share
second place and the next book ranks fourth.

```sql
.print '4. Bestsellers by copies sold'
WITH totals AS (
  SELECT book, sum(qty) AS copies
  FROM sales GROUP BY book
)
SELECT rank() OVER (ORDER BY copies DESC) AS pos,
       title, copies
FROM totals JOIN books ON id = book
ORDER BY pos, title;
```

**Expected output**

```text
4. Bestsellers by copies sold
pos    title     copies
---  ----------  ------
  1  Tiny Moons       4
  2  North Star       3
  2  Red Comet        3
  4  Blue Hour        2
```

### 5. Find the unsold title · 4:00–4:30

Turn the one book missing from the receipts into a JSON ad.

```sql
.print '5. Promote the unsold title online'
SELECT json_object('title',title,'usd',usd) AS ad
FROM books
WHERE id NOT IN (SELECT book FROM sales)
ORDER BY id;
```

**Expected output**

```text
5. Promote the unsold title online
              ad
-------------------------------
{"title":"Last Orbit","usd":20}
```

### 6. Compare the price lookup plans · 4:30–5:15

Ask for the lookup plan before and after `CREATE INDEX`. The first plan
scans the table. The second searches the new price index.

```sql
.print '6. Price lookup before and after indexing'
EXPLAIN QUERY PLAN
SELECT title FROM books WHERE usd < 15;
CREATE INDEX by_price ON books(usd);
EXPLAIN QUERY PLAN
SELECT title FROM books WHERE usd < 15;
```

**Expected output**

```text
6. Price lookup before and after indexing
QUERY PLAN
`--SCAN books
QUERY PLAN
`--SEARCH books USING INDEX by_price (usd<?)
```

### 7. Ring up the first copy of Last Orbit · 5:15–6:15

Receipt 6 exists before the savepoint. Rolling back to it undoes the
mistaken quantity of 99 and keeps the original sale of one copy.

```sql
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
```

**Expected output**

```text
7. First sale for Last Orbit
id  book  qty
--  ----  ---
 6     5   99
id  book  qty
--  ----  ---
 6     5    1
```

### 8. Recover deleted receipts · 6:15–7:00

Check the count inside the transaction, then roll back the entire
transaction. All six receipts return.

```sql
.print '8. Undo an accidental deletion'
BEGIN;
DELETE FROM sales;
SELECT count(*) AS receipts FROM sales;
ROLLBACK;
SELECT count(*) AS receipts FROM sales;
```

**Expected output**

```text
8. Undo an accidental deletion
receipts
--------
       0
receipts
--------
       6
```

### 9. Reject a zero-copy sale and retry · 7:00–8:00

**Expect one error in each terminal.** Line 89 violates `CHECK(qty > 0)`.
The failed insert leaves receipt 7 available. With `.bail off`, the script
continues and the corrected sale records two copies of Last Orbit.

```sql
.print '9. Reject zero copies, then retry'
.bail off
INSERT INTO sales VALUES (7,5,0);
INSERT INTO sales VALUES (7,5,2);
SELECT * FROM sales WHERE book = 5 ORDER BY id;
```

**Expected output including the diagnostic**

```text
9. Reject zero copies, then retry
Error near line 89: CHECK constraint failed: qty > 0
id  book  qty
--  ----  ---
 6     5    1
 7     5    2
```

### 10. Reopen the files and close the till · 8:00–9:00

Reopen each file to check what persisted. The three copies of Last Orbit
added $60 to the revenue from step 3.

```sql
.print '10. Reopen for the closing totals'
.open bookshop.db
SELECT count(*) AS receipts, sum(qty) AS copies,
       sum(qty * usd) AS revenue
FROM sales s JOIN books b ON b.id = s.book;
PRAGMA integrity_check;
PRAGMA foreign_key_check;
```

**Expected output**

```text
10. Reopen for the closing totals
receipts  copies  revenue
--------  ------  -------
       7      15      210
integrity_check
---------------
ok
```

Both shops should finish with **7 receipts, 15 copies and $210 revenue**.
`integrity_check` returns `ok`. The final `foreign_key_check` returns no
rows, so the prompt comes back without any further output.

## Quit and exchange files · 9:00–10:00

At each `sqlite>` prompt, enter this command.

```console
.quit
```

Immediately after returning to Bash in each terminal, check the exit status.

```bash
printf 'exit %d\n' "$?"
```

Both interactive sessions report `exit 1` because of the one intentional
error. The corrected sale is already committed.

Run this last Bash block in the **left terminal only**. C reads the
Pascal database first, then Pascal reads the C database. Both open the
files read-only. Finally, `cmp` checks every byte.

```bash
check='SELECT count(*), sum(qty), sum(qty * usd)
FROM sales s JOIN books b ON b.id = s.book;
PRAGMA integrity_check;
PRAGMA foreign_key_check;'
"$c" -batch -noinit -readonly "$work/pascal/bookshop.db" "$check" &&
"$pascal" -batch -noinit -readonly "$work/c/bookshop.db" "$check" &&
cmp "$work/c/bookshop.db" "$work/pascal/bookshop.db" &&
echo 'Files match.'
```

**Expected output**

```text
7|15|210
ok
7|15|210
ok
Files match.
```

The final message appears only when both readers and `cmp` exit 0.
The two files remain under `$work` for inspection.

## Optional file run

For a quicker pass, [start two fresh shops](#start-two-fresh-shops).
At the first `sqlite>` prompt in **both** terminals, run the copy of the
script from the parent directory and skip the manual SQL blocks.

```console
.read ../cli-demo.sql
```

Expect the same results with the filename included in the diagnostic.

```text
Error near line 89 of ../cli-demo.sql: CHECK constraint failed: qty > 0
```

After the closing totals and `ok`, follow the same quit and file
comparison steps. Always create a new workspace before another run.
