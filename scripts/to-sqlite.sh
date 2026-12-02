#!/usr/bin/env bash
# Builds a local SQLite database with FTS5 full-text search from data/**/*.jsonl.
#
#   scripts/to-sqlite.sh [output.sqlite]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
db="${1:-$root/provider-news.sqlite}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

rm -f "$db"

sqlite3 "$db" <<'SQL'
CREATE TABLE posts (
  id TEXT NOT NULL,
  source TEXT NOT NULL,
  date TEXT NOT NULL,
  title TEXT NOT NULL,
  url TEXT NOT NULL,
  tags TEXT NOT NULL,
  text TEXT NOT NULL,
  links TEXT NOT NULL,
  PRIMARY KEY (source, id)
);
CREATE INDEX idx_posts_date ON posts(date DESC);
CREATE VIRTUAL TABLE posts_fts USING fts5(
  title,
  text,
  tags,
  content='posts',
  content_rowid='rowid'
);
SQL

# Emit SQL INSERT statements safely quoted by jq.
jq -r '
  def sql: gsub("'\''"; "'\'''\''") | "'\''" + . + "'\''";
  "INSERT OR REPLACE INTO posts VALUES ("
  + (.id | sql) + ","
  + (.source | sql) + ","
  + (.date | sql) + ","
  + (.title | sql) + ","
  + (.url | sql) + ","
  + ((.tags | join(" ")) | sql) + ","
  + (.text | sql) + ","
  + ((.links | join(" ")) | sql)
  + ");"
' "$root"/data/*/*.jsonl >"$tmp/load.sql"

{
  echo "BEGIN;"
  cat "$tmp/load.sql"
  echo "INSERT INTO posts_fts(posts_fts) VALUES('rebuild');"
  echo "COMMIT;"
} | sqlite3 "$db"

sqlite3 "$db" "SELECT source, COUNT(*) FROM posts GROUP BY source ORDER BY source;"
