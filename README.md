# yoink

url > md

## features

- ~630 KB native binary, zero third-party dependencies (links only `libcurl` + `libc`)
- 445 KB (`~148 KB` gzip) freestanding `wasm32` package with zero host imports for Bun, Node, Deno, Workers, and browsers
- strips scripts, styles, hidden elements, zero-width chars, and control chars by default
- scopes to `<main>` automatically, with optional `--article`, `--frontmatter`, and CSS selector filtering
- reads URLs, local files, or stdin (`-`), and passes `text/markdown` responses through directly
- fetches multiple URLs concurrently over multiplexed HTTP/2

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

### windows

```sh
winget install hyperpuncher.yoink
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

# filter by CSS selector
yoink https://example.com -s "article p"

# convert piped HTML from stdin
curl -sS https://example.com | yoink - --base-url https://example.com

# write to file (format inferred from extension: .md or .html)
yoink https://example.com -o page.md

# fetch multiple URLs concurrently into a directory
yoink https://example.com/a https://example.com/b --out-dir ./pages -c 8
```

| option                    | description                                             |
| ------------------------- | ------------------------------------------------------- |
| `-o, --output <path>`     | write single-URL output to file                         |
| `--out-dir <dir>`         | write one file per URL into directory                   |
| `-s, --select <selector>` | CSS selector to extract matching elements               |
| `-f, --format <fmt>`      | output format: `md` or `html` (default: `md`)           |
| `-H, --header <hdr>`      | add custom HTTP header (repeatable)                     |
| `--base-url <url>`        | base URL for relative links (stdin or local files)      |
| `-c, --concurrency <n>`   | max parallel transfers for multiple URLs (default: `8`) |
| `--timeout <secs>`        | request timeout in seconds (default: `30`)              |
| `--proxy <url>`           | HTTP or SOCKS proxy URL                                 |
| `--article`               | prefer `<article>` and strip nav/aside/footer/header    |
| `--frontmatter`           | prepend YAML frontmatter (title, author, date, url)     |
| `--full`                  | extract full `<body>` instead of `<main>`               |
| `--raw`                   | disable default sanitization                            |
| `--version`               | show version                                            |

### typescript / wasm

```ts
import { loadYoink } from "@hyperpuncher/yoink";

const yoink = await loadYoink();
const html = await fetch("https://example.com").then((r) => r.text());
const md = yoink.extract(html, {
	baseUrl: "https://example.com",
	article: true,
	frontmatter: true,
});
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

> measured on Linux x86_64 (Arch) with 5 captured production pages (`en.wikipedia.org/wiki/Rust_(programming_language)`, `odin-lang.org/docs/overview/`, `docs.github.com`, `github.com/odin-lang/Odin`, `news.ycombinator.com`) replayed over loopback to remove network jitter, median of 3-7 runs, exact child `ru_maxrss` via `wait4`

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

> requires odin (`dev-2026-12`), just, and libcurl

```sh
just check
just test
just build release
just wasm
just bundle
```
