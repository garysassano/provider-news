#!/usr/bin/env bash
# Collects raw announcements and releases from cloud providers, developer
# platforms, CI runners and language toolchains into data/<source>/<YYYY>.jsonl.
#
#   scripts/fetch.sh <all|aws-whats-new|cloudflare-changelog|github-changelog|runs-on-releases|runs-on-action-releases|rust-releases|cargo-changelog|rustup-changelog|rust-blog|svelte-blog|svelte-releases|sveltekit-releases> [--backfill]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
target="${1:?usage: fetch.sh <all|aws-whats-new|cloudflare-changelog|github-changelog|runs-on-releases|runs-on-action-releases|rust-releases|cargo-changelog|rustup-changelog|rust-blog|svelte-blog|svelte-releases|sveltekit-releases> [--backfill]}"
backfill="${2:-}"
if [[ -n "$backfill" && "$backfill" != "--backfill" ]]; then
  echo "unknown flag: $backfill" >&2
  exit 2
fi

ua='news-archive/1.0 (+https://github.com/garysassano/news-archive)'
year_now="$(date -u +%Y)"
month_now="$(date -u +%m)"
day_now="$(date -u +%d)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl_get() {
  curl -fsSL \
    --retry 3 --retry-delay 5 --retry-all-errors \
    --connect-timeout 15 --max-time 60 \
    -A "$ua" "$@"
}

gh_api_get() {
  local url="$1"
  local token="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
  if [[ -n "$token" ]]; then
    curl_get \
      -H "Accept: application/vnd.github+json" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      -H "Authorization: Bearer $token" \
      "$url"
  else
    curl_get \
      -H "Accept: application/vnd.github+json" \
      -H "X-GitHub-Api-Version: 2022-11-28" \
      "$url"
  fi
}

# Shared jq library for decoding HTML entities, stripping markup, and extracting
# outbound URLs. Stored in a temp file and passed via -L.
cat <<'JQ' >"$tmp/lib.jq"
def hex_to_int:
  ascii_downcase | explode
  | reduce .[] as $c (0; . * 16 + (if $c >= 48 and $c <= 57 then $c - 48 else $c - 87 end));

def decode_html:
  gsub("&#x(?<h>[0-9a-fA-F]+);"; [.h | hex_to_int] | implode)
  | gsub("&#(?<n>[0-9]+);"; [.n | tonumber] | implode)
  | gsub("&nbsp;"; " ")
  | gsub("&rsquo;|&lsquo;|&apos;"; "'")
  | gsub("&rdquo;|&ldquo;|&quot;"; "\"")
  | gsub("&ndash;"; "-")
  | gsub("&mdash;"; "—")
  | gsub("&hellip;"; "...")
  | gsub("&lt;"; "<")
  | gsub("&gt;"; ">")
  | gsub("&amp;"; "&");

def strip_html:
  gsub("<script[\\s\\S]*?</script>"; " "; "i")
  | gsub("<style[\\s\\S]*?</style>"; " "; "i")
  | gsub("<svg[\\s\\S]*?</svg>"; " "; "i")
  | gsub("<[^>]+>"; " ")
  | decode_html
  | gsub("\\s+"; " ")
  | gsub("^ | $"; "");

def clean_text:
  decode_html
  | gsub("\\s+"; " ")
  | gsub("^ | $"; "");

def clean_markdown:
  gsub("<!--[^-]*-->"; " ")
  | gsub("</?(?:a|br|p|div|span|details|summary|img|hr)\\b[^>]*>"; " "; "i")
  | clean_text;

def extract_links:
  [scan("https?://[^\"'<>\\s\\)]+")
    | sub("[.,;:\\]]+$"; "")
    | gsub("&amp;"; "&")]
  | unique;

def norm_url:
  gsub(" "; "%20")
  | sub("^http://"; "https://")
  | sub("^https://blog\\.github\\.com/changelog/"; "https://github.blog/changelog/");
JQ

# Merges incoming normalized records (JSONL in $2) into data/$1/<YYYY>.jsonl,
# sorted ascending by (date, id). Preserves existing non-empty text/links if an
# incoming record has empty text, and preserves richer tags when incoming tags
# are a subset.
merge_source() {
  local source="$1"
  local incoming="$2"
  local outdir="$root/data/$source"
  mkdir -p "$outdir"

  local bad
  bad="$(jq -rs '[.[] | select((.id // "") == "" or ((.date // "") | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") | not) or (.title // "") == "" or (.url // "") == "")] | length' "$incoming")"
  if [[ "$bad" -gt 0 ]]; then
    echo "$source: $bad records failed schema validation" >&2
    return 1
  fi

  local years year existing merged total_added=0 total_updated=0 total_records=0
  years="$(jq -r '.date[:4]' "$incoming" | sort -u)"

  while IFS= read -r year; do
    [[ -n "$year" ]] || continue
    existing="$outdir/$year.jsonl"
    merged="$tmp/merged-$source-$year.jsonl"
    jq -c --arg y "$year" 'select(.date[:4] == $y)' "$incoming" >"$tmp/inc-$source-$year.jsonl"

    if [[ -f "$existing" ]]; then
      jq -cs '
        def merge_rec($old; $new):
          ($new + {
            tags: (if (($old.tags | length) > ($new.tags | length)) then (($old.tags + $new.tags) | unique) else $new.tags end),
            text: (if ($new.text == "" and $old.text != "") then $old.text else $new.text end),
            links: (if ($new.text == "" and ($new.links | length) == 0) then $old.links else $new.links end)
          });
        (.[0] | map({key: .id, value: .}) | from_entries) as $old_map
        | (.[1] | map({key: .id, value: .}) | from_entries) as $new_map
        | reduce ($new_map | to_entries[]) as $e (
            {map: $old_map, added: 0, updated: 0};
            if (.map | has($e.key)) then
              (merge_rec(.map[$e.key]; $e.value)) as $m
              | if $m != .map[$e.key] then
                  .map[$e.key] = $m | .updated += 1
                else
                  .
                end
            else
              .map[$e.key] = $e.value | .added += 1
            end
          )
        | {
            added,
            updated,
            rows: ([.map[]] | sort_by([.date, .id]))
          }
      ' <(jq -s '.' "$existing") <(jq -s '.' "$tmp/inc-$source-$year.jsonl") >"$tmp/res-$source-$year.json"
    else
      jq -s '
        (map({key: .id, value: .}) | from_entries | [.[]] | sort_by([.date, .id])) as $rows
        | {added: ($rows | length), updated: 0, rows: $rows}
      ' "$tmp/inc-$source-$year.jsonl" >"$tmp/res-$source-$year.json"
    fi

    local added updated
    added="$(jq -r '.added' "$tmp/res-$source-$year.json")"
    updated="$(jq -r '.updated' "$tmp/res-$source-$year.json")"
    total_added=$((total_added + added))
    total_updated=$((total_updated + updated))

    jq -c '.rows[]' "$tmp/res-$source-$year.json" >"$merged"
    mv "$merged" "$existing"
  done <<<"$years"

  total_records="$(cat "$outdir"/*.jsonl | wc -l | tr -d ' ')"
  echo "$source: $total_records total ($total_added added, $total_updated updated)"
}

fetch_aws() {
  local api='https://aws.amazon.com/api/dirs/items/search?item.directoryId=whats-new-v2&item.locale=en_US&size=500'
  local page year tag out n=0 dir="$tmp/aws"
  mkdir -p "$dir"

  if [[ "$backfill" == "--backfill" ]]; then
    # 1. Year-sliced pages from 2004 to current year.
    for year in $(seq 2004 "$year_now"); do
      for page in $(seq 0 19); do
        out="$dir/y-$n.json"
        n=$((n + 1))
        curl_get "$api&sort_by=item.additionalFields.postDateTime&sort_order=desc&page=$page&tags.id=whats-new-v2%23year%23$year" >"$out"
        [[ "$(jq '.items | length' "$out")" -eq 500 ]] || break
      done
    done
    # 2. Unfiltered newest 10,000 and oldest 10,000 to recover posts lacking year tags.
    for order in desc asc; do
      for page in $(seq 0 19); do
        out="$dir/$order-$page.json"
        curl_get "$api&sort_by=item.additionalFields.postDateTime&sort_order=$order&page=$page" >"$out"
        [[ "$(jq '.items | length' "$out")" -eq 500 ]] || break
      done
    done
    # 3. Key product slices to cover any untagged-year posts in the middle band.
    for tag in aws-iam aws-identity-and-access-management aws-iam-identity-center aws-single-sign-on aws-security-token-service aws-management-console aws-command-line-interface aws-organizations; do
      for page in $(seq 0 19); do
        out="$dir/tag-$tag-$page.json"
        curl_get "$api&sort_by=item.additionalFields.postDateTime&sort_order=desc&page=$page&tags.id=whats-new-v2%23general-products%23$tag" >"$out"
        [[ "$(jq '.items | length' "$out")" -eq 500 ]] || break
      done
    done
  else
    curl_get "$api&sort_by=item.additionalFields.postDateTime&sort_order=desc&page=0" >"$dir/latest-0.json"
  fi

  jq -L "$tmp" -cs '
    include "lib";
    [.[].items[]?]
    | unique_by(.item.name)[]
    | .item.additionalFields as $f
    | ($f.postBody // "") as $body
    | {
        id: .item.name,
        source: "aws-whats-new",
        date: ($f.postDateTime[:10]),
        title: (($f.headline // "") | clean_text),
        url: (($f.headlineUrl // "") | if startswith("/") then "https://aws.amazon.com" + . else . end | norm_url),
        tags: ([.tags[]? | select(.tagNamespaceId == "whats-new-v2#general-products") | .name] | unique),
        text: ($body | strip_html),
        links: ($body | extract_links)
      }
  ' "$dir"/*.json >"$tmp/aws-incoming.jsonl"

  local count min_expected=100
  [[ "$backfill" != "--backfill" ]] || min_expected=20000
  count="$(wc -l <"$tmp/aws-incoming.jsonl" | tr -d ' ')"
  if [[ "$count" -lt "$min_expected" ]]; then
    echo "aws-whats-new: canary failed — got $count items (expected >= $min_expected)" >&2
    return 1
  fi

  merge_source aws-whats-new "$tmp/aws-incoming.jsonl"
}

fetch_cloudflare() {
  local feed='https://developers.cloudflare.com/changelog/rss/index.xml'
  local xml="$tmp/cloudflare.xml"
  curl_get "$feed" >"$xml"

  yq -p xml -o json '.rss.channel.item' "$xml" | jq -L "$tmp" -c '
    include "lib";
    .[]
    | (.description // "") as $desc
    | (.link | norm_url) as $url
    | {
        id: $url,
        source: "cloudflare-changelog",
        date: (.pubDate | sub(" (GMT|[+-][0-9]{4})$"; "") | strptime("%a, %d %b %Y %H:%M:%S") | strftime("%Y-%m-%d")),
        title: ((.title // "") | clean_text),
        url: $url,
        tags: ([.category] | flatten | map(select(. != null) | tostring | clean_text) | unique),
        text: ($desc | strip_html),
        links: ($desc | extract_links)
      }
  ' >"$tmp/cf-incoming.jsonl"

  local count
  count="$(wc -l <"$tmp/cf-incoming.jsonl" | tr -d ' ')"
  if [[ "$count" -lt 1000 ]]; then
    echo "cloudflare-changelog: canary failed — got $count items (expected >= 1000)" >&2
    return 1
  fi

  merge_source cloudflare-changelog "$tmp/cf-incoming.jsonl"
}

fetch_github_body_one() {
  local url="$1"
  local outdir="$2"
  local hash html
  hash="$(printf '%s' "$url" | sha256sum | cut -d' ' -f1)"
  html="$outdir/$hash.html"
  if ! curl -fsSL --retry 2 --retry-delay 2 --connect-timeout 10 --max-time 30 -A "$ua" "$url" >"$html" 2>/dev/null; then
    echo "warn: failed to fetch body for $url" >&2
    rm -f "$html"
    return 0
  fi
  jq -L "$tmp" -Rsc --arg url "$url" '
    include "lib";
    (
      ([capture("class=\"markdown-body[^\"]*\">(?<b>[\\s\\S]*?)(?:<footer|class=\"_footer_|class=\"_relatedPosts_)").b] | first)
      // ([capture("<main[^>]*>(?<b>[\\s\\S]*?)(?:class=\"_footer_|class=\"_relatedPosts_|</main>)").b] | first)
      // ""
    ) as $body
    | {
        id: ($url | norm_url),
        text: ($body | strip_html),
        links: ($body | extract_links)
      }
  ' "$html" >"$outdir/$hash.json"
  rm -f "$html"
}

fetch_github() {
  local base='https://github.blog/changelog'
  local first="$year_now"
  if [[ "$backfill" == "--backfill" ]]; then
    first=2018
  elif [[ "$month_now" == "01" && "$((10#$day_now))" -le 7 ]]; then
    first=$((year_now - 1))
  fi

  local year html raw_count parsed_count existing_count
  : >"$tmp/gh-incoming.jsonl"

  for year in $(seq "$first" "$year_now"); do
    html="$tmp/gh-$year.html"
    curl_get "$base/$year/" >"$html"

    raw_count="$(jq -Rs 'split("data-entry") | length - 1' "$html")"
    jq -L "$tmp" -Rsc '
      include "lib";
      split("data-entry")[1:][]
      | . as $chunk
      | ($chunk | capture("datetime=\"(?<d>[0-9-]{10})\"").d) as $date
      | ($chunk | capture("href=\"(?<u>/changelog/[0-9]{4}-[^\"]+)\"").u) as $path
      | ($chunk | capture("href=\"/changelog/[0-9]{4}-[^\"]+\"[^>]*>\\s*<span[^>]*>(?<t>[\\s\\S]*?)</span>").t | strip_html) as $title
      | (([$chunk | capture("data-types=\"(?<v>[^\"]*)\"").v] | first // "") | split(" ") | map(select(. != ""))) as $types
      | (([$chunk | capture("data-labels=\"(?<v>[^\"]*)\"").v] | first // "") | split(" ") | map(select(. != ""))) as $labels
      | ("https://github.blog" + $path | norm_url) as $url
      | {
          id: $url,
          source: "github-changelog",
          date: $date,
          title: $title,
          url: $url,
          tags: (($types + $labels) | unique),
          text: "",
          links: []
        }
    ' "$html" >"$tmp/gh-$year.jsonl"

    parsed_count="$(wc -l <"$tmp/gh-$year.jsonl" | tr -d ' ')"
    if [[ "$raw_count" -eq 0 && ! ("$year" -eq "$year_now" && "$month_now" == "01" && "$((10#$day_now))" -le 7) ]]; then
      echo "github-changelog: canary failed for $year — 0 data-entry markers" >&2
      return 1
    fi
    if [[ "$parsed_count" -ne "$raw_count" ]]; then
      echo "github-changelog: canary failed for $year — parsed $parsed_count of $raw_count entries" >&2
      return 1
    fi

    if [[ -f "$root/data/github-changelog/$year.jsonl" ]]; then
      existing_count="$(wc -l <"$root/data/github-changelog/$year.jsonl" | tr -d ' ')"
      if [[ "$parsed_count" -lt "$existing_count" ]]; then
        echo "github-changelog: canary warning for $year — page has $parsed_count entries vs $existing_count archived" >&2
      fi
    fi

    cat "$tmp/gh-$year.jsonl" >>"$tmp/gh-incoming.jsonl"
  done

  # Merge index first so already-fetched bodies are preserved.
  merge_source github-changelog "$tmp/gh-incoming.jsonl" >/dev/null

  # Fetch bodies only for records in the scanned years that still have empty text.
  local need_urls="$tmp/gh-need-bodies.txt"
  : >"$need_urls"
  for year in $(seq "$first" "$year_now"); do
    if [[ -f "$root/data/github-changelog/$year.jsonl" ]]; then
      jq -r 'select(.text == "") | .url' "$root/data/github-changelog/$year.jsonl" >>"$need_urls"
    fi
  done

  local missing_count
  missing_count="$(wc -l <"$need_urls" | tr -d ' ')"
  if [[ "$missing_count" -gt 0 ]]; then
    echo "github-changelog: fetching $missing_count post bodies..." >&2
    local body_dir="$tmp/gh-bodies"
    mkdir -p "$body_dir"
    export ua tmp
    export -f fetch_github_body_one
    # shellcheck disable=SC2016
    xargs -r -P 8 -I{} bash -c 'fetch_github_body_one "$1" "$2"' _ {} "$body_dir" <"$need_urls"

    if compgen -G "$body_dir/*.json" >/dev/null; then
      jq -cs 'map({key: .id, value: .}) | from_entries' "$body_dir"/*.json >"$tmp/gh-body-map.json"
      for year in $(seq "$first" "$year_now"); do
        local yf="$root/data/github-changelog/$year.jsonl"
        [[ -f "$yf" ]] || continue
        jq -c --slurpfile bodies "$tmp/gh-body-map.json" '
          ($bodies[0][.id]) as $b
          | if ($b != null and $b.text != "") then
              . + {text: $b.text, links: $b.links}
            else
              .
            end
        ' "$yf" >"$tmp/gh-patched-$year.jsonl"
        mv "$tmp/gh-patched-$year.jsonl" "$yf"
      done
    fi
  fi

  local total_records with_body
  total_records="$(cat "$root/data/github-changelog"/*.jsonl | wc -l | tr -d ' ')"
  with_body="$(jq -r 'select(.text != "") | .id' "$root/data/github-changelog"/*.jsonl | wc -l | tr -d ' ')"
  echo "github-changelog: $total_records total ($with_body with body)"
}

fetch_github_releases() {
  local source="$1"
  local repo="$2"
  local min_daily="$3"
  local min_backfill="$4"
  local tag_mode="$5"
  local dir="$tmp/gh-$source"
  mkdir -p "$dir"

  local max_pages=1
  if [[ "$backfill" == "--backfill" ]]; then
    # GitHub Releases REST API caps pagination at 1,000 items (10 pages x 100).
    max_pages=10
  fi

  local page out count
  for page in $(seq 1 "$max_pages"); do
    out="$dir/page-$(printf '%02d' "$page").json"
    gh_api_get "https://api.github.com/repos/$repo/releases?per_page=100&page=$page" >"$out"
    count="$(jq 'length' "$out")"
    [[ "$count" -eq 100 ]] || break
  done

  jq -L "$tmp" -cs --arg source "$source" --arg mode "$tag_mode" '
    include "lib";
    [.[][]]
    | map(select((.draft | not) and (.prerelease | not)))
    | unique_by(.html_url)[]
    | (.html_url | norm_url) as $url
    | (.body // "") as $body
    | (if (.name // "") == "" then .tag_name else .name end) as $raw_title
    | (
        if $mode == "rust" then
          (["rust"] + [$body | scan("(?m)^##\\s+([^\\r\\n]+)") | .[0] | ascii_downcase | gsub("[^a-z0-9]+"; "-") | gsub("^-|-$"; "") | select(. != "")])
        elif $mode == "svelte" then
          ["svelte"]
        elif $mode == "sveltekit" then
          (
            if (.tag_name | startswith("@sveltejs/")) then
              (.tag_name | sub("^@sveltejs/"; "") | split("@")[0])
            else
              (.tag_name | split("@")[0])
            end
          ) as $pkg
          | ["sveltekit", $pkg]
        else
          [$mode]
        end
        | map(select(. != "")) | unique
      ) as $tags
    | {
        id: $url,
        source: $source,
        date: ((.published_at // .created_at)[:10]),
        title: ($raw_title | clean_text),
        url: $url,
        tags: $tags,
        text: ($body | clean_markdown),
        links: ($body | extract_links)
      }
  ' "$dir"/*.json >"$tmp/$source-incoming.jsonl"

  local got min_expected="$min_daily"
  [[ "$backfill" != "--backfill" ]] || min_expected="$min_backfill"
  got="$(wc -l <"$tmp/$source-incoming.jsonl" | tr -d ' ')"
  if [[ "$got" -lt "$min_expected" ]]; then
    echo "$source: canary failed — got $got releases (expected >= $min_expected)" >&2
    return 1
  fi

  merge_source "$source" "$tmp/$source-incoming.jsonl"
}

fetch_cargo_changelog() {
  local html="$tmp/cargo-changelog.html"
  curl_get 'https://doc.rust-lang.org/stable/cargo/CHANGELOG.html' >"$html"

  jq -L "$tmp" -Rsc '
    include "lib";
    (capture("<main>(?<m>[\\s\\S]*?)</main>").m)
    | split("<h2 id=\"cargo-")[1:][]
    | capture("^(?<anchor>[^\"]+)\"><a[^>]*>Cargo (?<ver>[0-9]+\\.[0-9]+(?:\\.[0-9]+)?) \\((?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})\\)</a></h2>(?<body>[\\s\\S]*)$")
    | ("https://doc.rust-lang.org/stable/cargo/CHANGELOG.html#cargo-" + .anchor) as $url
    | (["cargo"] + [.body | scan("<h3[^>]*><a[^>]*>(?<h>[^<]+)</a></h3>") | .[0] | ascii_downcase | gsub("[^a-z0-9]+"; "-") | gsub("^-|-$"; "") | select(. != "")]) as $tags
    | {
        id: $url,
        source: "cargo-changelog",
        date: .date,
        title: ("Cargo " + .ver),
        url: $url,
        tags: ($tags | unique),
        text: (.body | strip_html),
        links: (.body | extract_links)
      }
  ' "$html" >"$tmp/cargo-incoming.jsonl"

  local count
  count="$(wc -l <"$tmp/cargo-incoming.jsonl" | tr -d ' ')"
  if [[ "$count" -lt 60 ]]; then
    echo "cargo-changelog: canary failed — got $count releases (expected >= 60)" >&2
    return 1
  fi

  merge_source cargo-changelog "$tmp/cargo-incoming.jsonl"
}

fetch_rustup_changelog() {
  local md="$tmp/rustup-changelog.md"
  curl_get 'https://raw.githubusercontent.com/rust-lang/rustup/stable/CHANGELOG.md' >"$md"

  jq -L "$tmp" -Rsc '
    include "lib";
    ("\n" + .)
    | split("\n## [")[1:][]
    | capture("^(?<ver>[0-9]+\\.[0-9]+\\.[0-9]+)\\] - (?<date>[0-9]{4}-[0-9]{2}-[0-9]{2})[^\\n]*\\n(?<body>[\\s\\S]*)$")
    | ("https://github.com/rust-lang/rustup/releases/tag/" + .ver) as $url
    | (.body | gsub("(?m)^\\[[^\\]]+\\]:\\s+https?://[^\\n]+\\n?"; "")) as $clean_body
    | {
        id: $url,
        source: "rustup-changelog",
        date: .date,
        title: ("rustup " + .ver),
        url: $url,
        tags: ["rustup"],
        text: ($clean_body | clean_text),
        links: (.body | extract_links)
      }
  ' "$md" >"$tmp/rustup-incoming.jsonl"

  local count
  count="$(wc -l <"$tmp/rustup-incoming.jsonl" | tr -d ' ')"
  if [[ "$count" -lt 50 ]]; then
    echo "rustup-changelog: canary failed — got $count releases (expected >= 50)" >&2
    return 1
  fi

  merge_source rustup-changelog "$tmp/rustup-incoming.jsonl"
}

fetch_rust_blog() {
  if [[ "$backfill" == "--backfill" ]]; then
    local tar="$tmp/rust-blog.tar.gz"
    local dir="$tmp/rust-blog"
    mkdir -p "$dir"
    curl_get 'https://github.com/rust-lang/blog.rust-lang.org/archive/refs/heads/main.tar.gz' >"$tar"
    tar -xzf "$tar" -C "$dir" --strip-components=1

    local incoming="$tmp/rust-blog-incoming.jsonl"
    : >"$incoming"

    local f fm_json body_file
    while IFS= read -r f; do
      # Extract TOML frontmatter between the first two +++ lines and the markdown body.
      awk '
        BEGIN { state = 0 }
        /^\+\+\+[[:space:]]*$/ { state++; next }
        state == 1 { print > fm }
        state >= 2 { print > body }
      ' fm="$tmp/rb-fm.toml" body="$tmp/rb-body.md" "$f"

      [[ -s "$tmp/rb-fm.toml" ]] || continue
      if ! fm_json="$(yq -p toml -o json '.' "$tmp/rb-fm.toml" 2>/dev/null)"; then
        continue
      fi

      body_file="$tmp/rb-body.md"
      [[ -f "$body_file" ]] || : >"$body_file"

      jq -L "$tmp" -Rsc --argjson fm "$fm_json" --arg file "$(basename "$f")" '
        include "lib";
        ($fm.path // "") as $path
        | (
            if ($path | test("^[0-9]{4}/[0-9]{2}/[0-9]{2}/")) then
              ($path | capture("^(?<y>[0-9]{4})/(?<m>[0-9]{2})/(?<d>[0-9]{2})/"))
              | "\(.y)-\(.m)-\(.d)"
            elif (($fm.date // "" | tostring) | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}")) then
              ($fm.date | tostring)[:10]
            else
              ""
            end
          ) as $date
        | select($date != "" and $path != "" and ($fm.title // "") != "")
        | ("https://blog.rust-lang.org/" + ($path | sub("^/"; "") | sub("/$"; "")) + "/" | norm_url) as $url
        | (["rust-blog"] + ($fm.taxonomies.tags // [] | map(tostring | ascii_downcase))) as $tags
        | {
            id: $url,
            source: "rust-blog",
            date: $date,
            title: ($fm.title | tostring | clean_text),
            url: $url,
            tags: ($tags | unique),
            text: (clean_markdown),
            links: (extract_links)
          }
      ' "$body_file" >>"$incoming"
      rm -f "$tmp/rb-fm.toml" "$tmp/rb-body.md"
    done < <(find "$dir/content" -maxdepth 2 -name '*.md' ! -name '_index.md' ! -path '*/inside-rust/*' | sort)

    local count
    count="$(wc -l <"$incoming" | tr -d ' ')"
    if [[ "$count" -lt 300 ]]; then
      echo "rust-blog: backfill canary failed — got $count posts (expected >= 300)" >&2
      return 1
    fi

    merge_source rust-blog "$incoming"
  else
    local xml="$tmp/rust-blog.xml"
    curl_get 'https://blog.rust-lang.org/feed.xml' >"$xml"

    yq -p xml -o json '.feed.entry' "$xml" | jq -L "$tmp" -c '
      include "lib";
      (if type == "array" then . else [.] end)[]
      | ((.id // "") | sub("/?$"; "/") | norm_url) as $url
      | (if (.content | type) == "object" then (.content["+content"] // "") else (.content // "") end) as $body
      | {
          id: $url,
          source: "rust-blog",
          date: ((.published // .updated)[:10]),
          title: ((.title // "") | tostring | clean_text),
          url: $url,
          tags: ["rust-blog"],
          text: ($body | strip_html),
          links: ($body | extract_links)
        }
    ' >"$tmp/rust-blog-incoming.jsonl"

    local count
    count="$(wc -l <"$tmp/rust-blog-incoming.jsonl" | tr -d ' ')"
    if [[ "$count" -lt 5 ]]; then
      echo "rust-blog: canary failed — got $count posts (expected >= 5)" >&2
      return 1
    fi

    merge_source rust-blog "$tmp/rust-blog-incoming.jsonl"
  fi
}

fetch_svelte_blog() {
  local xml="$tmp/svelte-blog.xml"
  curl_get 'https://svelte.dev/blog/rss.xml' >"$xml"

  yq -p xml -o json '.rss.channel.item' "$xml" | jq -L "$tmp" -c '
    include "lib";
    .[]
    | (.description // "") as $desc
    | ($desc | gsub("href=\"/"; "href=\"https://svelte.dev/")) as $desc_abs
    | (.link | norm_url) as $url
    | ((.title // "") | clean_text) as $title
    | (["svelte-blog"] + (if ($title | test("What.?s new in Svelte"; "i")) then ["whats-new"] else [] end)) as $tags
    | {
        id: $url,
        source: "svelte-blog",
        date: (.pubDate | sub(" (GMT|[+-][0-9]{4})$"; "") | strptime("%a, %d %b %Y %H:%M:%S") | strftime("%Y-%m-%d")),
        title: $title,
        url: $url,
        tags: ($tags | unique),
        text: ($desc | strip_html),
        links: ($desc_abs | extract_links)
      }
  ' >"$tmp/svelte-blog-incoming.jsonl"

  local count
  count="$(wc -l <"$tmp/svelte-blog-incoming.jsonl" | tr -d ' ')"
  if [[ "$count" -lt 80 ]]; then
    echo "svelte-blog: canary failed — got $count posts (expected >= 80)" >&2
    return 1
  fi

  merge_source svelte-blog "$tmp/svelte-blog-incoming.jsonl"
}

case "$target" in
all)
  fetch_aws
  fetch_cloudflare
  fetch_github
  fetch_github_releases runs-on-releases runs-on/runs-on 50 70 runs-on
  fetch_github_releases runs-on-action-releases runs-on/action 10 12 runs-on-action
  fetch_github_releases rust-releases rust-lang/rust 50 100 rust
  fetch_cargo_changelog
  fetch_rustup_changelog
  fetch_rust_blog
  fetch_svelte_blog
  fetch_github_releases svelte-releases sveltejs/svelte 50 300 svelte
  fetch_github_releases sveltekit-releases sveltejs/kit 50 500 sveltekit
  ;;
aws-whats-new) fetch_aws ;;
cloudflare-changelog) fetch_cloudflare ;;
github-changelog) fetch_github ;;
runs-on-releases) fetch_github_releases runs-on-releases runs-on/runs-on 50 70 runs-on ;;
runs-on-action-releases) fetch_github_releases runs-on-action-releases runs-on/action 10 12 runs-on-action ;;
rust-releases) fetch_github_releases rust-releases rust-lang/rust 50 100 rust ;;
cargo-changelog) fetch_cargo_changelog ;;
rustup-changelog) fetch_rustup_changelog ;;
rust-blog) fetch_rust_blog ;;
svelte-blog) fetch_svelte_blog ;;
svelte-releases) fetch_github_releases svelte-releases sveltejs/svelte 50 300 svelte ;;
sveltekit-releases) fetch_github_releases sveltekit-releases sveltejs/kit 50 500 sveltekit ;;
*)
  echo "unknown source: $target" >&2
  exit 2
  ;;
esac
