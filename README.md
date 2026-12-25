# yoink

url > md

## features

- ~870 KB native binary, zero third-party dependencies (links only `libcurl` + `libc`)
- 619 KB (`~206 KB` gzip) freestanding `wasm32` package with zero host imports for Bun, Node, Deno, Workers, and browsers
- strips scripts, styles, hidden elements, zero-width chars, and control chars by default
- scopes to `<main>` automatically, with `--article`, `--frontmatter`, `-f json`, and CSS selector filtering
- extracts structured threads directly from DOM (Hacker News, Reddit, X, Mastodon, GitHub, Gmail, Substack)
- preserves MathML/LaTeX equations, Obsidian/GitHub callouts, footnotes, code blocks, and content SVGs
- CJK and multilingual prose detection, BCP 47 `language`, and CJK-aware `wordCount`
- reads URLs, local files, or stdin (`-`), passes `text/markdown` through directly, and fetches concurrently over HTTP/2

## install

### arch

```sh
paru -S yoink-bin
```

```sh
paru -S yoink-git
```

### macos

```sh
brew install hyperpuncher/tap/yoink
```

### binaries

download from [releases](https://github.com/hyperpuncher/yoink/releases/latest) (linux, macos, windows)

### npm / wasm

```sh
bun add @hyperpuncher/yoink
```

### agent skill

```sh
bunx skills add -g hyperpuncher/yoink
```

## usage

### cli

```sh
yoink <url|file|->... [options]
```

```sh
# print clean markdown to stdout
yoink https://example.com

# extract article with YAML frontmatter
yoink https://example.com/post --article --frontmatter

# extract article and metadata as JSON
yoink https://example.com/post --article -f json

# filter by CSS selector
yoink https://example.com -s "article p"

# convert piped HTML from stdin
curl -sS https://example.com | yoink - --base-url https://example.com

# write to file (format inferred from extension: .md, .html, or .json)
yoink https://example.com -o page.md

# fetch multiple URLs concurrently into a directory
yoink https://example.com/a https://example.com/b --out-dir ./pages -c 8
```

| option                    | description                                                                                       |
| ------------------------- | ------------------------------------------------------------------------------------------------- |
| `-o, --output <path>`     | write single-URL output to file                                                                   |
| `--out-dir <dir>`         | write one file per URL into directory                                                             |
| `-s, --select <selector>` | CSS selector to extract matching elements                                                         |
| `-f, --format <fmt>`      | output format: `md`, `html`, or `json` (default: `md`)                                            |
| `-H, --header <hdr>`      | add custom HTTP header (repeatable)                                                               |
| `--base-url <url>`        | base URL for relative links (stdin or local files)                                                |
| `-c, --concurrency <n>`   | max parallel transfers for multiple URLs (default: `8`)                                           |
| `--timeout <secs>`        | request timeout in seconds (default: `30`)                                                        |
| `--proxy <url>`           | HTTP or SOCKS proxy URL                                                                           |
| `--article`               | prefer `<article>` and strip nav/aside/footer/header                                              |
| `--frontmatter`           | prepend YAML frontmatter (title, author, date, domain, language, image, favicon, word_count, url) |
| `--full`                  | extract full `<body>` instead of `<main>`                                                         |
| `--raw`                   | disable default sanitization                                                                      |
| `--version`               | show version                                                                                      |

### typescript / wasm

```ts
import { loadYoink } from "@hyperpuncher/yoink";

const yoink = await loadYoink();
const html = await fetch("https://example.com").then((r) => r.text());
// structured metadata + clean markdown content
const doc = yoink.parse(html, { baseUrl: "https://example.com" });
// { title, author, description, published, site, domain, language, image, favicon, url, wordCount, content }

// or raw markdown / html / json string output
const md = yoink.extract(html, {
	baseUrl: "https://example.com",
	article: true,
	frontmatter: true,
});
```

for Cloudflare Workers, Vite, or bundled environments, pass a pre-compiled `WebAssembly.Module`, `URL`, `Response`, or `Uint8Array`:

```ts
import { loadYoink } from "@hyperpuncher/yoink";
import wasmModule from "@hyperpuncher/yoink/yoink.wasm";

const yoink = await loadYoink(wasmModule);
```

## benchmarks

### cli

<div>
	<picture>
		<source
			srcset=".github/benchmarks-dark.svg"
			media="(prefers-color-scheme: dark)"
		>
		<source
			srcset=".github/benchmarks-light.svg"
			media="(prefers-color-scheme: light)"
		>
		<img src=".github/benchmarks-dark.svg" alt="yoink real-world benchmark results">
	</picture>
</div>

> measured on Linux x86_64 (Arch) across a uniform 50-fixture stride (every 5th sorted fixture) of the 250-page `defuddle` test suite (374 KB HTML) replayed over loopback HTTP to remove network jitter, exact child wall time and `ru_maxrss` via `posix_spawn` + `wait4`, and unicode token F1 against `defuddle` expected Markdown bodies

### wasm / typescript

<div>
	<picture>
		<source
			srcset=".github/benchmarks-wasm-dark.svg"
			media="(prefers-color-scheme: dark)"
		>
		<source
			srcset=".github/benchmarks-wasm-light.svg"
			media="(prefers-color-scheme: light)"
		>
		<img src=".github/benchmarks-wasm-dark.svg" alt="yoink wasm vs defuddle benchmark results">
	</picture>
</div>

## built with

- [odin](https://odin-lang.org/)
- [libcurl](https://curl.se/libcurl/)

## development

> requires odin (`dev-2026-12a`), just, and libcurl

```sh
just check
just test
just build release
just wasm
just test-wasm
just bundle
```
