# news-archive

Daily raw JSONL archive of announcements, changelogs and releases from cloud providers, developer platforms, CI runners and language toolchains, kept permanently in one normalized format so downstream repositories (such as [omnifob](https://github.com/garysassano/omnifob) and the `knowledge-*` repositories) can run and evolve their own filters without re-scraping upstream endpoints or losing history.

This repository merges the former `provider-news` (renamed) and `toolchain-news` (archived) archives.

## Sources

Downstream filters select sources by directory name; the category is for orientation only.

| Category  | Directory                       | Upstream                                                      | Coverage                 | Notes                                                                                                                                                                               |
| --------- | ------------------------------- | ------------------------------------------------------------- | ------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Cloud     | `data/aws-whats-new/`           | AWS What's New JSON directory (`whats-new-v2`)                | 2004 to present          | Backfill combines year slices, newest 10k, oldest 10k and key product slices to capture posts lacking a year tag.                                                                   |
| Cloud     | `data/cloudflare-changelog/`    | Cloudflare Developer Changelog RSS                            | February 2024 to present | Full RSS feed upserted daily so history survives if the feed is ever truncated.                                                                                                     |
| Platform  | `data/github-changelog/`        | GitHub Changelog yearly pages (`github.blog/changelog/YYYY/`) | 2018 to present          | Titles, types and labels from yearly pages; article text and outbound links fetched incrementally per unseen post.                                                                  |
| CI runner | `data/runs-on-releases/`        | `runs-on/runs-on` GitHub Releases                             | 2023 to present          | Stable RunsOn releases. The website changelog (`runs-on.com/changelog/`) mirrors these releases in shorter form and has no feed, so it is not collected separately.                 |
| CI runner | `data/runs-on-action-releases/` | `runs-on/action` GitHub Releases                              | 2024 to present          | Stable releases of the RunsOn job action, which are published only on GitHub.                                                                                                       |
| Toolchain | `data/rust-releases/`           | `rust-lang/rust` GitHub Releases                              | 2020 to present          | Full Language, Compiler, Libraries, Cargo and Compatibility Notes per stable and point release.                                                                                     |
| Toolchain | `data/cargo-changelog/`         | Cargo Book (`doc.rust-lang.org/stable/cargo/`)                | 2018 to present          | Detailed Cargo-specific changelog entries per release (`Cargo 1.30` onward).                                                                                                        |
| Toolchain | `data/rustup-changelog/`        | `rust-lang/rustup` (`stable` branch `CHANGELOG.md`)           | 2016 to present          | Full `rustup` release history (`0.1.7` onward); `rustup` does not publish GitHub Releases.                                                                                          |
| Toolchain | `data/rust-blog/`               | Official Rust Blog (`blog.rust-lang.org`)                     | 2014 to present          | Daily runs read `feed.xml`; `--backfill` reads the full post archive from `rust-lang/blog.rust-lang.org`.                                                                           |
| Toolchain | `data/svelte-blog/`             | Official Svelte Blog (`svelte.dev/blog/rss.xml`)              | 2016 to present          | Full RSS archive including monthly "What's new in Svelte" roundups (Svelte, SvelteKit, CLI, DevTools, MCP).                                                                         |
| Toolchain | `data/svelte-releases/`         | `sveltejs/svelte` GitHub Releases                             | 2023 to present          | Stable `svelte` package releases from GitHub Releases.                                                                                                                              |
| Toolchain | `data/sveltekit-releases/`      | `sveltejs/kit` GitHub Releases                                | 2023 to present          | Stable `@sveltejs/kit` and official `@sveltejs/adapter-*` releases, tagged by package name (REST API caps initial backfill at 1,000 items; daily upserts preserve history forward). |

GitHub Releases sources skip drafts and prereleases and read the API with the workflow token when `GH_TOKEN` is set.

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
scripts/fetch.sh runs-on-releases
```

Pass `--backfill` to scan the complete upstream history for a source.

Build a local SQLite database with FTS5 full-text search (gitignored):

```sh
scripts/to-sqlite.sh news-archive.sqlite
```

Downstream workflows can check out this repository with `fetch-depth: 1` and filter `data/<source>/*.jsonl` directly with `jq`.
