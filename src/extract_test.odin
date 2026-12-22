#+build !freestanding
package yoink

import "core:strings"
import "core:testing"
import "vendor:curl"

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

	out, err := extract_content(html, Extract_Options{format = .md})
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect_value(t, out, "DSD\n\nVisible text here\n")

	raw_out, raw_err := extract_content(html, Extract_Options{format = .md, raw = true})
	defer delete(raw_out)
	defer delete(raw_err)
	testing.expect_value(t, raw_err, "")
	testing.expect(t, strings.contains(raw_out, "hidden div"))
}

@(test)
test_css_selector_and_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html := "<body><nav>Menu</nav><article><h2>One</h2><p>First</p></article><article><h2>Two</h2><p>Second</p></article></body>"

	out, err := extract_content(html, Extract_Options{format = .md, css_selector = "article"})
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect(t, !strings.contains(out, "Menu"))
	testing.expect(t, strings.contains(out, "## One"))
	testing.expect(t, strings.contains(out, "## Two"))

	empty_out, empty_err := extract_content(
		html,
		Extract_Options{format = .md, css_selector = ".missing"},
	)
	defer delete(empty_out)
	defer delete(empty_err)
	testing.expect_value(t, empty_err, "")
	testing.expect_value(t, empty_out, "")

	bad_out, bad_err := extract_content(html, Extract_Options{format = .md, css_selector = "div["})
	defer delete(bad_out)
	defer delete(bad_err)
	testing.expect(t, len(bad_err) > 0)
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
		"<pre><code class='language-odin'>main :: proc() {\n\treturn\n}</code></pre>" +
		"<ul><li>Alpha</li><li>Beta<ol><li>Sub 1</li><li>Sub 2</li></ol></li></ul>" +
		"<table><thead><tr><th>Name</th><th>Note</th></tr></thead><tbody><tr><td>a</td><td>x|y</td></tr></tbody></table>" +
		"</body>"

	out, err := extract_content(
		html,
		Extract_Options{format = .md, base_url = "https://example.com/guide/intro.html"},
	)
	defer delete(out)
	defer delete(err)

	testing.expect_value(t, err, "")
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
	testing.expect(t, strings.contains(out, "```odin\nmain :: proc()"))
	testing.expect(t, strings.contains(out, "- Alpha"))
	testing.expect(t, strings.contains(out, "    1. Sub 1"))
	testing.expect(t, strings.contains(out, "| Name | Note |"))
	testing.expect(t, strings.contains(out, "| --- | --- |"))
	testing.expect(t, strings.contains(out, "| a | x\\|y |"))
}

@(test)
test_html_and_markdown_passthrough :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html := "<body><h1>Head</h1><p>Body\u200b text</p><script>bad()</script></body>"
	html_out, html_err := extract_content(
		html,
		Extract_Options{format = .html, css_selector = "p"},
	)
	defer delete(html_out)
	defer delete(html_err)
	testing.expect_value(t, html_err, "")
	testing.expect_value(t, html_out, "<p>Body text</p>\n")

	md_out, md_err := extract_content(
		"# Direct\u200b Markdown\n",
		Extract_Options{format = .md, content_type = "text/markdown; charset=utf-8"},
	)
	defer delete(md_out)
	defer delete(md_err)
	testing.expect_value(t, md_err, "")
	testing.expect_value(t, md_out, "# Direct Markdown\n")
}

@(test)
test_accept_encoding_priority :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	all := build_accept_encoding(
		curl.VERSION_ZSTD | curl.VERSION_BROTLI | curl.VERSION_LIBZ,
		context.temp_allocator,
	)
	testing.expect_value(t, all, "zstd, br, gzip, deflate")

	no_zstd := build_accept_encoding(
		curl.VERSION_BROTLI | curl.VERSION_LIBZ,
		context.temp_allocator,
	)
	testing.expect_value(t, no_zstd, "br, gzip, deflate")

	zlib_only := build_accept_encoding(curl.VERSION_LIBZ, context.temp_allocator)
	testing.expect_value(t, zlib_only, "gzip, deflate")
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

	rel_host := url_to_rel_path("https://example.com/", true, .html, context.temp_allocator)
	testing.expect_value(t, rel_host, "example.com/index.html")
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
	out, err := extract_content(html, Extract_Options{format = .md})
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect(t, strings.contains(out, "# Doc"))
	testing.expect(t, !strings.contains(out, "Site Nav"))
	testing.expect(t, !strings.contains(out, "Foot"))

	// --full keeps full <body>
	full_out, full_err := extract_content(html, Extract_Options{format = .md, full = true})
	defer delete(full_out)
	defer delete(full_err)
	testing.expect_value(t, full_err, "")
	testing.expect(t, strings.contains(full_out, "Site Nav"))
	testing.expect(t, strings.contains(full_out, "# Doc"))
	testing.expect(t, strings.contains(full_out, "Foot"))

	// Tiny <main> (< 200 bytes) falls back to <body>
	tiny := "<body><nav>Keep Me</nav><main><p>Short</p></main></body>"
	tiny_out, tiny_err := extract_content(tiny, Extract_Options{format = .md})
	defer delete(tiny_out)
	defer delete(tiny_err)
	testing.expect_value(t, tiny_err, "")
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

	out, err := extract_content(
		html,
		Extract_Options {
			format = .md,
			css_selector = "#box > p.lead[data-kind^='doc' i]:not(.skip)",
		},
	)
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect_value(t, out, "A \u2014 B \u00a9 \u2019\n")

	list_out, list_err := extract_content(html, Extract_Options{format = .md, css_selector = "ul"})
	defer delete(list_out)
	defer delete(list_err)
	testing.expect_value(t, list_err, "")
	testing.expect_value(t, list_out, "- One\n- Two\n")
}

@(test)
test_resolve_url_and_nested_layout_table :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	u1 := resolve_url("https://docs.python.org/3/library/asyncio.html", "../_static/py.svg")
	defer delete(u1)
	testing.expect_value(t, u1, "https://docs.python.org/3/_static/py.svg")

	u2 := resolve_url("https://example.com/docs/page", "?tab=2#top")
	defer delete(u2)
	testing.expect_value(t, u2, "https://example.com/docs/page?tab=2#top")

	html := "<body><table><tr><td><table><tr><td>Story 1</td></tr><tr><td>Story 2</td></tr></table></td></tr></table></body>"
	out, err := extract_content(html, Extract_Options{format = .md})
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect(t, strings.contains(out, "Story 1"))
	testing.expect(t, strings.contains(out, "Story 2"))
	testing.expect(t, len(out) < 100)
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
			"<body><main><nav>Sidebar TOC</nav><article><header><h1>Post Title</h1></header><p>",
			long_body,
			"</p><aside>Related links</aside><footer>Share</footer></article></main></body>",
		},
		context.temp_allocator,
	)

	out, err := extract_content(html, Extract_Options{format = .md, article = true})
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect(t, strings.contains(out, "# Post Title"))
	testing.expect(t, strings.contains(out, "Article body sentence"))
	testing.expect(t, !strings.contains(out, "Sidebar TOC"))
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
	multi_out, multi_err := extract_content(
		multi_html,
		Extract_Options{format = .md, article = true},
	)
	defer delete(multi_out)
	defer delete(multi_err)
	testing.expect_value(t, multi_err, "")
	testing.expect(t, strings.contains(multi_out, "First"))
	testing.expect(t, strings.contains(multi_out, "Second"))
}

@(test)
test_pre_code_wrappers_and_gutters :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html := "<body><pre><code class=\"language-py\"><span class=\"doc-code-line\"><span class=\"ln\">1</span><span class=\"cl\">p = 61</span></span><span class=\"doc-code-line\"><span style=\"-webkit-user-select:none;user-select:none\"> 2</span><span class=\"cl\">q = 53</span></span></code></pre></body>"
	out, err := extract_content(html, Extract_Options{format = .md})
	defer delete(out)
	defer delete(err)
	testing.expect_value(t, err, "")
	testing.expect(t, strings.contains(out, "```py\np = 61\nq = 53\n```"))
}

@(test)
test_frontmatter_opt_in :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	html := `<html><head><title>Guide &amp; Tips</title><meta property="article:author" content="https://example.com/@jane"><meta name="author" content="Jane Doe"><meta name="description" content="A clean test"><meta property="article:published_time" content="2026-01-02"><meta property="og:site_name" content="Example"></head><body><main><h1>Hello</h1><p>Body text.</p></main></body></html>`

	plain, err1 := extract_content(
		html,
		Extract_Options{format = .md, base_url = "https://example.com/p"},
	)
	defer delete(plain)
	defer delete(err1)
	testing.expect_value(t, err1, "")
	testing.expect(t, !strings.has_prefix(plain, "---\n"))

	with_fm, err2 := extract_content(
		html,
		Extract_Options{format = .md, base_url = "https://example.com/p", frontmatter = true},
	)
	defer delete(with_fm)
	defer delete(err2)
	testing.expect_value(t, err2, "")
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
	ld_out, err3 := extract_content(
		ld_html,
		Extract_Options{format = .md, base_url = "https://example.com/", frontmatter = true},
	)
	defer delete(ld_out)
	defer delete(err3)
	testing.expect_value(t, err3, "")
	testing.expect(t, strings.contains(ld_out, "title: LD Title\n"))
	testing.expect(t, strings.contains(ld_out, "author: Ali\n"))
	testing.expect(t, strings.contains(ld_out, "published: 2026-03-04\n"))
	testing.expect(t, strings.contains(ld_out, "[Link](https://example.com/sub/page.html)"))
	testing.expect(t, strings.contains(ld_out, "می\u200cشود ab"))
}
