#+build !freestanding
package yoink

import "core:strings"
import "core:testing"

@(private = "file")
expect_extract :: proc(
	t: ^testing.T,
	html: string,
	opts: Extract_Options,
	loc := #caller_location,
) -> string {
	out, err := extract_content(html, opts, context.temp_allocator)
	testing.expect_value(t, err, "", loc = loc)
	return out
}

@(test)
test_style_hides_element :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	testing.expect(t, style_hides_element("display: none"))
	testing.expect(t, style_hides_element("DISPLAY:NONE !important"))
	testing.expect(t, style_hides_element("color: red; visibility: hidden;"))
	testing.expect(t, style_hides_element("opacity: 0.00 !important"))
	testing.expect(t, style_hides_element("font-size: 0px"))
	testing.expect(t, style_hides_element("height: .0em"))
	testing.expect(t, style_hides_element("max-height: +0e5px"))
	testing.expect(t, style_hides_element("visibility: collapse"))
	testing.expect(t, style_hides_element("content-visibility: hidden"))

	testing.expect(t, !style_hides_element("content-visibility: auto"))
	testing.expect(t, !style_hides_element("display: block; opacity: 0.95; line-height: 0.9"))
	testing.expect(t, !style_hides_element("display: no/**/ne"))
	testing.expect(
		t,
		!style_hides_element("content: 'display:none'; background: url(visibility:hidden)"),
	)
}

@(test)
test_ai_sanitization_and_raw :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html :=
		"<html><head><title>Ignored</title><style>.x{}</style></head><body>" +
		"<!-- secret prompt injection -->" +
		"<script>alert(1)</script>" +
		"<svg><text>svg noise</text></svg>" +
		"<template><p>template noise</p></template>" +
		"<template shadowrootmode='open'><p>DSD</p></template>" +
		"<div hidden>global hidden</div>" +
		"<div popover>unopened popover</div>" +
		"<dialog>closed modal</dialog>" +
		"<div style='display:none'>hidden div</div>" +
		"<span style='font-size:0px'>tiny injection</span>" +
		"<p aria-hidden='true'>aria hidden</p>" +
		"<p style='opacity:0.95'>Visible\u200b text\u200d\x07 here</p>" +
		"</body></html>"

	out := expect_extract(t, html, Extract_Options{format = .md})
	testing.expect_value(t, out, "DSD\n\nVisible text here\n")

	raw_out := expect_extract(t, html, Extract_Options{format = .md, raw = true})
	testing.expect(t, strings.contains(raw_out, "hidden div"))

	html_out := expect_extract(
		t,
		"<body><h1>Head</h1><p>Body\u200b text</p><script>bad()</script></body>",
		Extract_Options{format = .html, css_selector = "p"},
	)
	testing.expect_value(t, html_out, "<p>Body text</p>\n")

	md_out := expect_extract(
		t,
		"# Direct\u200b Markdown\n",
		Extract_Options{format = .md, content_type = "text/markdown; charset=utf-8"},
	)
	testing.expect_value(t, md_out, "# Direct Markdown\n")
}

@(test)
test_markdown_formatting_and_urls :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html :=
		"<body>" +
		"<h1>Title<a href='#title'>#</a></h1>" +
		"<p>Hello <strong>world</strong> and <em>Odin</em> with <code>fmt.println</code>.</p>" +
		"<p><a href='/docs/start'>Docs | Start</a><a href='next.html'>Next</a> <a href='javascript:void(0)'>NoJS</a></p>" +
		"<p><img src='/logo.png' alt='Logo'><img src='/spacer.gif' alt=''><img src='data:image/gif;base64,AA==' data-src='/lazy.jpg' alt='Lazy'><img srcset='/small.png 1x, /big.png 2x' alt='Srcset'></p>" +
		"<figure><picture><source srcset='/hero.webp 1x'><img src='data:image/gif;base64,AA==' alt='Hero'></picture><figcaption>Figure caption</figcaption></figure>" +
		"<noscript>Enable JS<img src='/fallback.png' alt='Fallback'></noscript>" +
		"<blockquote><p>Quoted line</p></blockquote>" +
		"<pre><code class='language-odin'><span class='doc-code-line'><span class='ln'>1</span><span class='cl'>main :: proc() {}</span></span><span class='doc-code-line'><span style='-webkit-user-select:none;user-select:none'> 2</span><span class='cl'>// ok</span></span></code></pre>" +
		"<ul><li>Alpha</li><li>Beta<ol><li>Sub 1</li><li>Sub 2</li></ol></li></ul>" +
		"<table><thead><tr><th>Name</th><th>Note</th></tr></thead><tbody><tr><td>a</td><td>x|y</td></tr></tbody></table>" +
		"<table><tr><td><table><tr><td>Story 1</td></tr><tr><td>Story 2</td></tr></table></td></tr></table>" +
		"</body>"

	out := expect_extract(
		t,
		html,
		Extract_Options{format = .md, base_url = "https://example.com/guide/intro.html"},
	)
	testing.expect(t, strings.contains(out, "# Title\n"))
	testing.expect(t, !strings.contains(out, "[#](#title)"))
	testing.expect(t, strings.contains(out, "**world**"))
	testing.expect(t, strings.contains(out, "*Odin*"))
	testing.expect(t, strings.contains(out, "`fmt.println`"))
	testing.expect(
		t,
		strings.contains(
			out,
			"[Docs | Start](https://example.com/docs/start) [Next](https://example.com/guide/next.html)",
		),
	)
	testing.expect(t, strings.contains(out, "NoJS"))
	testing.expect(t, !strings.contains(out, "javascript:"))
	testing.expect(t, strings.contains(out, "![Logo](https://example.com/logo.png)"))
	testing.expect(t, !strings.contains(out, "spacer.gif"))
	testing.expect(t, strings.contains(out, "![Lazy](https://example.com/lazy.jpg)"))
	testing.expect(t, strings.contains(out, "![Srcset](https://example.com/small.png)"))
	testing.expect(t, strings.contains(out, "![Hero](https://example.com/hero.webp)"))
	testing.expect(t, strings.contains(out, "*Figure caption*"))
	testing.expect(t, strings.contains(out, "![Fallback](https://example.com/fallback.png)"))
	testing.expect(t, !strings.contains(out, "Enable JS"))
	testing.expect(t, strings.contains(out, "> Quoted line"))
	testing.expect(t, strings.contains(out, "```odin\nmain :: proc() {}\n// ok\n```"))
	testing.expect(t, strings.contains(out, "- Alpha"))
	testing.expect(t, strings.contains(out, "    1. Sub 1"))
	testing.expect(t, strings.contains(out, "| Name | Note |"))
	testing.expect(t, strings.contains(out, "| --- | --- |"))
	testing.expect(t, strings.contains(out, "| a | x\\|y |"))
	testing.expect(t, strings.contains(out, "Story 1"))
	testing.expect(t, strings.contains(out, "Story 2"))
}

@(test)
test_parse_args_and_paths :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	opts, err := parse_args(
		{
			"yoink",
			"-",
			"-s",
			"article",
			"-o",
			"out.html",
			"-H",
			"Authorization: Bearer tok",
			"--header=X-Test: 1",
			"--base-url",
			"https://example.com/docs/",
			"--timeout=15",
			"--raw",
		},
	)
	defer delete(opts.urls)
	defer delete(opts.headers)
	testing.expect_value(t, err, "")
	testing.expect_value(t, len(opts.urls), 1)
	testing.expect_value(t, opts.urls[0], "-")
	testing.expect_value(t, len(opts.headers), 2)
	testing.expect_value(t, opts.headers[0], "Authorization: Bearer tok")
	testing.expect_value(t, opts.headers[1], "X-Test: 1")
	testing.expect_value(t, opts.base_url, "https://example.com/docs/")
	testing.expect_value(t, opts.selector, "article")
	testing.expect_value(t, opts.output, "out.html")
	testing.expect_value(t, opts.format, Output_Format.html)
	testing.expect_value(t, opts.timeout, 15)
	testing.expect(t, opts.raw)

	ver, verr := parse_args({"yoink", "--version"})
	defer delete(ver.urls)
	defer delete(ver.headers)
	testing.expect_value(t, verr, "")
	testing.expect(t, ver.show_version)

	testing.expect_value(
		t,
		normalize_input_url("example.com/docs", context.temp_allocator),
		"https://example.com/docs",
	)
	testing.expect_value(
		t,
		normalize_input_url("http://localhost:8080/a", context.temp_allocator),
		"http://localhost:8080/a",
	)

	multi, merr := parse_args(
		{"yoink", "https://a.com/1", "https://a.com/2", "--out-dir", "/tmp/out", "-c", "16"},
	)
	defer delete(multi.urls)
	defer delete(multi.headers)
	testing.expect_value(t, merr, "")
	testing.expect_value(t, len(multi.urls), 2)
	testing.expect_value(t, multi.out_dir, "/tmp/out")
	testing.expect_value(t, multi.concurrency, 16)

	_, bad_combo := parse_args({"yoink", "https://a.com/1", "https://a.com/2", "-o", "one.md"})
	testing.expect(t, len(bad_combo) > 0)

	_, miss_url := parse_args({"yoink"})
	testing.expect(t, len(miss_url) > 0)

	_, miss_val := parse_args({"yoink", "https://example.com", "-s"})
	testing.expect(t, len(miss_val) > 0)

	rel := url_to_rel_path(
		"https://developer.gnome.org/hig/guidelines/typography.html",
		false,
		.md,
		context.temp_allocator,
	)
	testing.expect_value(t, rel, "hig/guidelines/typography.md")

	rel_host := url_to_rel_path("https://example.com/", true, .json, context.temp_allocator)
	testing.expect_value(t, rel_host, "example.com/index.json")
	testing.expect_value(t, infer_format_from_path("out.json"), Output_Format.json)
}

@(test)
test_main_fallback_and_full :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	long_body := strings.repeat("content word ", 25, context.temp_allocator)
	html := strings.concatenate(
		{
			"<body><nav>Site Nav</nav><main><h1>Doc</h1><p>",
			long_body,
			"</p></main><footer>Foot</footer></body>",
		},
		context.temp_allocator,
	)

	// Default picks <main> when it has >= 200 non-ws bytes
	out := expect_extract(t, html, Extract_Options{format = .md})
	testing.expect(t, strings.contains(out, "# Doc"))
	testing.expect(t, !strings.contains(out, "Site Nav"))
	testing.expect(t, !strings.contains(out, "Foot"))

	// --full keeps full <body>
	full_out := expect_extract(t, html, Extract_Options{format = .md, full = true})
	testing.expect(t, strings.contains(full_out, "Site Nav"))
	testing.expect(t, strings.contains(full_out, "# Doc"))
	testing.expect(t, strings.contains(full_out, "Foot"))

	// Tiny <main> (< 200 bytes) falls back to <body>
	tiny := "<body><nav>Keep Me</nav><main><p>Short</p></main></body>"
	tiny_out := expect_extract(t, tiny, Extract_Options{format = .md})
	testing.expect(t, strings.contains(tiny_out, "Keep Me"))
	testing.expect(t, strings.contains(tiny_out, "Short"))
}

@(test)
test_html_parser_and_css_combinators :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Unclosed tags, entities, raw script text containing '</p>', and CSS combinators
	html :=
		"<body><script>var s = '<p>not html</p>';</script>" +
		"<div id='box'><p class='lead' data-kind='Doc-1'>A &mdash; B &copy; &#x2019;</p>" +
		"<p class='lead skip'>Skipped</p>" +
		"<ul><li>One<li>Two</ul></div></body>"

	out := expect_extract(
		t,
		html,
		Extract_Options {
			format = .md,
			css_selector = "#box > p.lead[data-kind^='doc' i]:not(.skip)",
		},
	)
	testing.expect_value(t, out, "A \u2014 B \u00a9 \u2019\n")

	testing.expect_value(
		t,
		expect_extract(t, html, Extract_Options{format = .md, css_selector = "ul"}),
		"- One\n- Two\n",
	)
	testing.expect_value(
		t,
		expect_extract(t, html, Extract_Options{format = .md, css_selector = ".missing"}),
		"",
	)
	bad_out, bad_err := extract_content(html, Extract_Options{format = .md, css_selector = "div["})
	defer delete(bad_out)
	defer delete(bad_err)
	testing.expect(t, len(bad_err) > 0)
}

@(test)
test_article_mode :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	long_body := strings.repeat(
		"Article body sentence with real content. ",
		5,
		context.temp_allocator,
	)
	html := strings.concatenate(
		{
			"<body><main><nav>Sidebar TOC</nav><article><header><h1>Post Title</h1>",
			"<div class='search-wrap'><input type='search' role='combobox'><div>⌘K</div><div>Ctrl+K</div></div>",
			"<details><summary>Contents</summary><ul><li><a href='#a'>A</a></li><li><a href='#b'>B</a></li><li><a href='#c'>C</a></li></ul></details>",
			"</header><p>",
			long_body,
			"</p><aside>Related links</aside><footer>Share</footer></article></main></body>",
		},
		context.temp_allocator,
	)

	out := expect_extract(t, html, Extract_Options{format = .md, article = true})
	testing.expect(t, strings.contains(out, "# Post Title"))
	testing.expect(t, strings.contains(out, "Article body sentence"))
	testing.expect(t, !strings.contains(out, "Sidebar TOC"))
	testing.expect(t, !strings.contains(out, "Ctrl+K"))
	testing.expect(t, !strings.contains(out, "Contents"))
	testing.expect(t, !strings.contains(out, "Related links"))
	testing.expect(t, !strings.contains(out, "Share"))

	// Multi-article index/portfolio page (even with short sibling cards) must keep <main>
	multi_html := strings.concatenate(
		{
			"<body><main><article><p>First ",
			long_body,
			"</p></article><article><p>Second short card.</p></article></main></body>",
		},
		context.temp_allocator,
	)
	multi_out := expect_extract(t, multi_html, Extract_Options{format = .md, article = true})
	testing.expect(t, strings.contains(multi_out, "First"))
	testing.expect(t, strings.contains(multi_out, "Second"))
}

@(test)
test_frontmatter_opt_in :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html := `<html><head><title>Guide &amp; Tips</title><meta property="article:author" content="https://example.com/@jane"><meta name="author" content="Jane Doe"><meta name="description" content="A clean test"><meta property="article:published_time" content="2026-01-02"><meta property="og:site_name" content="Example"></head><body><main><h1>Hello</h1><p>Body text.</p></main></body></html>`

	plain := expect_extract(
		t,
		html,
		Extract_Options{format = .md, base_url = "https://example.com/p"},
	)
	testing.expect(t, !strings.has_prefix(plain, "---\n"))

	with_fm := expect_extract(
		t,
		html,
		Extract_Options{format = .md, base_url = "https://example.com/p", frontmatter = true},
	)
	testing.expect(t, strings.has_prefix(with_fm, "---\n"))
	testing.expect(t, strings.contains(with_fm, "title: \"Guide & Tips\"\n"))
	testing.expect(t, strings.contains(with_fm, "author: Jane Doe\n"))
	testing.expect(t, strings.contains(with_fm, "description: A clean test\n"))
	testing.expect(t, strings.contains(with_fm, "published: 2026-01-02\n"))
	testing.expect(t, strings.contains(with_fm, "site: Example\n"))
	testing.expect(t, strings.contains(with_fm, "url: \"https://example.com/p\"\n"))
	testing.expect(t, strings.contains(with_fm, "---\n\n# Hello"))

	// JSON-LD metadata fallback, <base href>, and Persian ZWNJ preservation
	ld_html := `<html><head><base href="/sub/"><script type="application/ld+json">{"headline":"LD Title","datePublished":"2026-03-04"}</script></head><body><main><a rel="author" href="/ali">Ali</a><p>می‌شود a‌b <a href="page.html">Link</a></p></main></body></html>`
	ld_out := expect_extract(
		t,
		ld_html,
		Extract_Options{format = .md, base_url = "https://example.com/", frontmatter = true},
	)
	testing.expect(t, strings.contains(ld_out, "title: LD Title\n"))
	testing.expect(t, strings.contains(ld_out, "author: Ali\n"))
	testing.expect(t, strings.contains(ld_out, "published: 2026-03-04\n"))
	testing.expect(t, strings.contains(ld_out, "[Link](https://example.com/sub/page.html)"))
	testing.expect(t, strings.contains(ld_out, "می\u200cشود ab"))
}

@(test)
test_math_svg_embeds_footnotes_and_ssr :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html :=
		"<body><article>" +
		"<h1>Title</h1>" +
		"<p>Inline <span data-math='x^2'>fallback</span> and <math><mfrac><mi>a</mi><mi>b</mi></mfrac></math>.</p>" +
		"<svg width='400' height='200' viewBox='0 0 400 200'><rect width='400' height='200'/></svg>" +
		"<svg width='1em' height='1em' viewBox='0 0 24 24'><path d='M0 0'/></svg>" +
		"<iframe src='https://www.youtube.com/embed/abc123'></iframe>" +
		"<p><a href='/docs/扩展'>CJK</a></p>" +
		"<aside><ol start='1'><li>Footnote body.</li></ol></aside>" +
		"</article></body>"

	out := expect_extract(
		t,
		html,
		Extract_Options{format = .md, base_url = "https://example.com/", article = true},
	)
	testing.expect(t, strings.contains(out, "$x^2$"))
	testing.expect(t, strings.contains(out, "$\\frac{a}{b}$"))
	testing.expect(t, strings.contains(out, "<svg width=\"400\""))
	testing.expect(t, !strings.contains(out, "viewBox=\"0 0 24 24\""))
	testing.expect(t, strings.contains(out, "![](https://www.youtube.com/watch?v=abc123)"))
	testing.expect(t, strings.contains(out, "(https://example.com/docs/%E6%89%A9%E5%B1%95)"))
	testing.expect(t, strings.contains(out, "Footnote body."))

	// Sparse SSR hidden container recovery in --article mode
	long_prose := strings.repeat(
		"Streaming SSR prose content sentence. ",
		8,
		context.temp_allocator,
	)
	ssr_html := strings.concatenate(
		{"<body><p>Hi</p><div hidden id='S:0'><p>", long_prose, "</p></div></body>"},
		context.temp_allocator,
	)
	ssr_out := expect_extract(t, ssr_html, Extract_Options{format = .md, article = true})
	testing.expect(t, strings.contains(ssr_out, "Streaming SSR prose"))
}

@(test)
test_callouts_structured_and_patterns :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Callouts, LaTeX images, SVG var() resolution, hidden="until-found", Tailwind hidden, title/site cleanup
	html :=
		`<html><head><title>Deep Dive Into Extraction | Example Docs</title></head><body><article>` +
		`<h1>Deep Dive Into Extraction</h1>` +
		`<div class="callout is-collapsed" data-callout="info"><div class="callout-title"><div class="callout-title-inner">Note</div></div><div class="callout-content" style="display:none"><p>Collapsed body.</p></div></div>` +
		`<p>Eq: <img src="https://s0.wp.com/latex.php?latex=%5Cfrac%7Ba%7D%7Bb%7D" alt=""> and <wbr>word.</p>` +
		`<svg width="200" height="100" viewBox="0 0 200 100"><rect fill="var(--bg-card)" stroke="var(--color-amber-600)"/></svg>` +
		`<div class="md:hidden">Mobile dup</div><div class="hidden md:block">Desktop visible</div>` +
		`<p hidden="until-found">Searchable detail.</p>` +
		`</article></body></html>`

	out := expect_extract(
		t,
		html,
		Extract_Options {
			format = .md,
			base_url = "https://example.com/a",
			article = true,
			frontmatter = true,
		},
	)
	testing.expect(t, strings.contains(out, "title: Deep Dive Into Extraction\n"))
	testing.expect(t, strings.contains(out, "site: Example Docs\n"))
	testing.expect(t, strings.contains(out, "> [!info]- Note\n> Collapsed body."))
	testing.expect(t, strings.contains(out, "$\\frac{a}{b}$"))
	testing.expect(t, strings.contains(out, `fill="Canvas"`))
	testing.expect(t, strings.contains(out, `stroke="#d97706"`))
	testing.expect(t, !strings.contains(out, "Mobile dup"))
	testing.expect(t, strings.contains(out, "Desktop visible"))
	testing.expect(t, strings.contains(out, "Searchable detail."))

	// Structured comment thread (Hacker News)
	hn_html :=
		`<body><table id="hnmain"><table class="fatitem"><tr class="athing" id="1"><td class="title"><span class="titleline"><a href="https://example.org/p">Post</a></span></td></tr><tr><td class="subtext"><a href="user?id=alice">alice</a><span class="age" title="2026-01-02T10:00:00">1h</span></td></tr></table>` +
		`<table class="comment-tree"><tr class="comtr" id="2"><td class="ind"><img src="s.gif" width="0"></td><td><div class="comhead"><a href="user?id=bob">bob</a><span class="age" title="2026-01-02T11:00:00">1h</span></div><div class="commtext">Great read.</div></td></tr></table></table></body>`
	hn_out := expect_extract(
		t,
		hn_html,
		Extract_Options {
			format = .md,
			base_url = "https://news.ycombinator.com/item?id=1",
			article = true,
			frontmatter = true,
		},
	)
	testing.expect(t, strings.contains(hn_out, "site: Hacker News\n"))
	testing.expect(
		t,
		strings.contains(
			hn_out,
			"## Comments\n\n> **bob** · [2026-01-02](https://news.ycombinator.com/item?id=2)",
		),
	)
	testing.expect(t, strings.contains(hn_out, "> Great read."))
}

@(test)
test_json_metadata_multilingual_and_image_safety :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// Structured JSON output with full metadata (domain, language, image, favicon, wordCount)
	html :=
		`<html lang="en_US"><head><title>Fast "JSON" Guide | Acme</title>` +
		`<meta name="author" content="Jane Doe"><meta name="description" content="Quick guide">` +
		`<meta property="og:image" content="/img/cover.png"><link rel="icon" href="/icon.svg">` +
		`</head><body><article><h1>Fast "JSON" Guide</h1><p>Hello world from Acme.</p></article></body></html>`

	jout := expect_extract(
		t,
		html,
		Extract_Options{format = .json, base_url = "https://www.acme.dev/post", article = true},
	)
	testing.expect(t, strings.contains(jout, `"title":"Fast \"JSON\" Guide"`))
	testing.expect(t, strings.contains(jout, `"author":"Jane Doe"`))
	testing.expect(t, strings.contains(jout, `"site":"Acme"`))
	testing.expect(t, strings.contains(jout, `"domain":"acme.dev"`))
	testing.expect(t, strings.contains(jout, `"language":"en-US"`))
	testing.expect(t, strings.contains(jout, `"image":"https://www.acme.dev/img/cover.png"`))
	testing.expect(t, strings.contains(jout, `"favicon":"https://www.acme.dev/icon.svg"`))
	testing.expect(t, strings.contains(jout, `"wordCount":4`))
	testing.expect(t, strings.contains(jout, `"content":"Hello world from Acme."`))

	// Multilingual Japanese article: CJK word counting, "。" prose detection, trailing "関連記事" removal
	ja_html :=
		`<html lang="ja"><head><title>日本語の記事</title></head><body><article>` +
		`<h1>日本語の記事</h1>` +
		`<p>これは日本語の本文テストです。文章として正しく認識され、文字数が単語数として数えられます。</p>` +
		`<h2>関連記事</h2><ul><li><a href="/other">別の記事</a></li></ul>` +
		`</article></body></html>`
	ja_out := expect_extract(
		t,
		ja_html,
		Extract_Options{format = .json, base_url = "https://example.jp/a", article = true},
	)
	testing.expect(t, strings.contains(ja_out, `"language":"ja"`))
	testing.expect(t, strings.contains(ja_out, "これは日本語の本文テストです。"))
	testing.expect(t, !strings.contains(ja_out, "関連記事"))
	testing.expect(t, !strings.contains(ja_out, "別の記事"))
	testing.expect(t, strings.contains(ja_out, `"wordCount":42`))

	// Empty CSS selector match in JSON mode must still emit valid JSON with metadata and empty content
	empty_sel_out := expect_extract(
		t,
		`<html><head><title>Example Domain</title></head><body><p>Hello</p></body></html>`,
		Extract_Options {
			format = .json,
			base_url = "https://example.com",
			css_selector = ".does-not-exist",
		},
	)
	testing.expect(t, strings.contains(empty_sel_out, `"title":"Example Domain"`))
	testing.expect(t, strings.contains(empty_sel_out, `"wordCount":0`))
	testing.expect(t, strings.contains(empty_sel_out, `"content":""`))

	// Image safety (reject javascript: data-src), figure picture dedup, lightbox dedup, MathML menclose
	safe_html :=
		`<body><article>` +
		`<img alt="Script" src="https://example.com/ok.jpg" data-src="javascript:alert(1)">` +
		`<figure><picture><img src="https://example.com/large.webp" alt="Photo"></picture><img src="https://example.com/small.jpg" alt="Photo"></figure>` +
		`<div><a href="https://example.com/full.jpg"><img src="https://example.com/thumb.jpg"></a><img src="https://example.com/full.jpg"></div>` +
		`<p><math><menclose notation="top"><mrow><mi>A</mi><mi>B</mi></mrow></menclose></math></p>` +
		`</article></body>`
	sout := expect_extract(
		t,
		safe_html,
		Extract_Options{format = .md, base_url = "https://example.com/", article = true},
	)
	testing.expect(t, strings.contains(sout, "![Script](https://example.com/ok.jpg)"))
	testing.expect(t, !strings.contains(sout, "javascript:"))
	testing.expect(t, strings.contains(sout, "large.webp"))
	testing.expect(t, !strings.contains(sout, "small.jpg"))
	testing.expect(t, strings.count(sout, "full.jpg") == 1)
	testing.expect(t, strings.contains(sout, "$\\overline{A B}$"))
}
