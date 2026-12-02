# provider-news

Daily raw JSONL archive of cloud and developer platform announcements, kept permanently so downstream repositories (such as [omnifob](https://github.com/garysassano/omnifob) and `knowledge-*` repositories) can run and evolve their own filters without re-scraping upstream endpoints or losing history.

## Sources

| Directory                    | Upstream                                                      | Coverage                 | Notes                                                                                                              |
| ---------------------------- | ------------------------------------------------------------- | ------------------------ | ------------------------------------------------------------------------------------------------------------------ |
| `data/aws-whats-new/`        | AWS What's New JSON directory (`whats-new-v2`)                | 2004 to present          | Backfill combines year slices, newest 10k, oldest 10k and key product slices to capture posts lacking a year tag.  |
| `data/cloudflare-changelog/` | Cloudflare Developer Changelog RSS                            | February 2024 to present | Full RSS feed upserted daily so history survives if the feed is ever truncated.                                    |
| `data/github-changelog/`     | GitHub Changelog yearly pages (`github.blog/changelog/YYYY/`) | 2018 to present          | Titles, types and labels from yearly pages; article text and outbound links fetched incrementally per unseen post. |

## Record format

Each source is stored as plain-text JSONL partitioned by publication year (`data/<source>/YYYY.jsonl`), sorted ascending by `(date, id)` so past years stay immutable and daily updates append cleanly at the end of the current year's file.

```json
{
  "id": "unique-id-or-canonical-url",
  "source": "aws-whats-new",
  "date": "2026-12-01",
  "title": "Decoded plain-text headline",
  "url": "https://aws.amazon.com/about-aws/whats-new/2026/12/...",
  "tags": ["aws-iam", "aws-iam-identity-center"],
  "text": "HTML-stripped, whitespace-normalized body text",
  "links": ["https://aws.amazon.com/blogs/security/..."]
}
```

Plain `.jsonl` without Git LFS is intentional: Git zlib-compresses and delta-compresses appends to plain text files (~10 KB/day, a few MB/year), whereas LFS or `.jsonl.gz` would store a full new copy of the current year's file on every daily commit and burn through LFS bandwidth quotas on daily downstream checkouts.

## Usage

Run daily collection for one or all sources:

```sh
scripts/fetch.sh all
scripts/fetch.sh aws-whats-new
scripts/fetch.sh cloudflare-changelog
scripts/fetch.sh github-changelog
```

Pass `--backfill` to scan the complete upstream history for a source.

Build a local SQLite database with FTS5 full-text search (gitignored):

```sh
scripts/to-sqlite.sh provider-news.sqlite
```

Downstream workflows can check out this repository with `fetch-depth: 1` and filter `data/<source>/*.jsonl` directly with `jq`.
