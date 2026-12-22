---
name: yoink
description: Fetch web pages as clean Markdown from the terminal. Use for reading docs, articles, static pages, or batch-fetching multiple URLs.
compatibility: Requires yoink
---

`yoink <url>... [options]`: prints sanitized Markdown to stdout (strips scripts, styles, hidden elements, zero-width/control chars; scopes to `<main>`; passes `text/markdown` through directly).

flags: `-s, --select <css>`, `-o, --output <path>`, `--out-dir <dir>`, `-f, --format md|html|json`, `-H, --header <hdr>`, `--base-url <url>`, `-c, --concurrency <n>`, `--timeout <secs>`, `--proxy <url>`, `--article`, `--frontmatter`, `--full`, `--raw`, `--version` (accepts URLs, local files, or `-` for stdin)
