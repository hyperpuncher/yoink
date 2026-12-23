package yoink

import "core:fmt"
import "core:net"
import "core:strings"

Output_Format :: enum {
	md,
	html,
	json,
}

MAIN_MIN_TEXT_BYTES :: 200

Extract_Options :: struct {
	format:       Output_Format,
	css_selector: string,
	base_url:     string,
	content_type: string,
	full:         bool,
	article:      bool,
	frontmatter:  bool,
	raw:          bool,
}

extract_content :: proc(
	body: string,
	opts: Extract_Options,
	allocator := context.allocator,
) -> (
	output: string,
	err_msg: string,
) {
	css_selector := strings.trim_space(opts.css_selector)
	if is_markdown_content_type(opts.content_type) &&
	   len(css_selector) == 0 &&
	   opts.format != .html {
		clean := opts.raw ? body : strip_invisible_chars(body, context.temp_allocator)
		if opts.format == .json {
			meta: [Meta_Field]string
			meta[.url] = strings.trim_space(opts.base_url)
			populate_url_meta(&meta)
			b := strings.builder_make(0, len(clean) + 256, allocator)
			write_json_result(&b, meta, count_words(clean), clean)
			return strings.to_string(b), ""
		}
		return strings.clone(clean, allocator), ""
	}

	doc := parse_html(body, allocator)
	defer doc_destroy(&doc)

	root := doc_root(&doc)
	sparse_body := false
	if !opts.raw {
		if body_node := doc_body(&doc); body_node != NO_NODE {
			root = body_node
		}
		sparse_body = opts.article && !has_visible_text_bytes(&doc, root, MAIN_MIN_TEXT_BYTES)
		sanitize_dom(&doc, root, sparse_body)
	}

	if sparse_body && (opts.format == .md || opts.format == .json) && len(css_selector) == 0 {
		if bb_body, bb_meta := extract_bbcode_data_md(&doc, opts.base_url, context.temp_allocator);
		   len(bb_body) > 0 {
			return finalize_extracted_md(&doc, opts, bb_body, bb_meta, allocator), ""
		}
	}

	if opts.article &&
	   !opts.raw &&
	   !opts.full &&
	   (opts.format == .md || opts.format == .json) &&
	   len(css_selector) == 0 {
		if struct_body, smeta := extract_structured_md(
			&doc,
			root,
			opts.base_url,
			context.temp_allocator,
		); len(struct_body) > 0 {
			return finalize_extracted_md(&doc, opts, struct_body, smeta, allocator), ""
		}
	}

	default_targets: [2]Node_ID
	targets: []Node_ID
	if len(css_selector) > 0 {
		selected, sel_err := select_nodes(&doc, root, css_selector, context.temp_allocator)
		if sel_err != .None {
			return "", fmt.aprintf("invalid CSS selector: %s", css_selector, allocator = allocator)
		}
		targets = selected[:]
	} else {
		target := root
		n_targets := 1
		narrowed_article := false
		if !opts.raw && !opts.full {
			if main_node := find_first_tag(&doc, root, "main"); main_node != NO_NODE {
				if has_at_least_text_bytes(&doc, main_node, MAIN_MIN_TEXT_BYTES) {
					target = main_node
				}
			}
			if opts.article {
				if art, count := find_single_article(&doc, target); count == 1 {
					target = art
					narrowed_article = true
				} else if count == 0 {
					if art_cls := find_article_class_container(&doc, target); art_cls != NO_NODE {
						target = art_cls
						narrowed_article = true
					}
				}
			}
		}
		if len(targets) == 0 {
			if opts.article && !opts.raw {
				strip_article_chrome(&doc, target)
				if doc.nodes[target].tag == "article" {
					strip_trailing_link_sections(&doc, target)
				}
			}
			default_targets[0] = target
			n_targets = 1
			if narrowed_article {
				if fn_node := find_external_footnotes(&doc, root, target); fn_node != NO_NODE {
					default_targets[1] = fn_node
					n_targets = 2
				}
			}
			targets = default_targets[:n_targets]
		}
	}

	if len(targets) == 0 && opts.format != .json {
		return "", ""
	}

	sanitize := !opts.raw
	effective_base := opts.base_url
	if sanitize && opts.format != .html {
		if base_href := find_base_href(&doc); len(base_href) > 0 {
			effective_base = resolve_url(opts.base_url, base_href, context.temp_allocator)
		}
	}
	want_meta := opts.format == .json || (opts.frontmatter && opts.format == .md)
	meta: [Meta_Field]string
	if want_meta {
		meta = extract_document_meta(&doc, effective_base)
	}
	if opts.article && !opts.raw && len(targets) > 0 {
		if len(meta[.title]) > 0 {
			strip_duplicate_h1(&doc, targets[0], meta[.title])
		}
		strip_article_patterns(&doc, targets[0], meta[.title])
	}
	if len(targets) == 1 && !want_meta && opts.format == .md {
		return node_to_markdown(&doc, targets[0], effective_base, sanitize, allocator), ""
	}

	if opts.format == .html {
		b := strings.builder_make(0, 4096, allocator)
		html_b := strings.builder_make(0, 2048, context.temp_allocator)
		for target, idx in targets {
			if idx > 0 {
				strings.write_byte(&b, '\n')
			}
			strings.builder_reset(&html_b)
			serialize_html(&doc, target, &html_b)
			raw_html := strings.to_string(html_b)
			if sanitize {
				strings.write_string(&b, strip_invisible_chars(raw_html, context.temp_allocator))
			} else {
				strings.write_string(&b, raw_html)
			}
		}
		if strings.builder_len(b) > 0 {
			strings.write_byte(&b, '\n')
		}
		return strings.to_string(b), ""
	}

	md_b := strings.builder_make(0, 4096, context.temp_allocator)
	for target, idx in targets {
		if idx > 0 {
			strings.write_string(&md_b, "\n\n")
		}
		chunk := node_to_markdown(&doc, target, effective_base, sanitize, context.temp_allocator)
		strings.write_string(&md_b, strings.trim_right(chunk, "\n"))
	}
	md_body := strings.to_string(md_b)
	return emit_md_or_json(meta, md_body, opts, allocator), ""
}

is_markdown_content_type :: proc(ct: string) -> bool {
	if len(ct) == 0 {
		return false
	}
	media, _, _ := strings.partition(ct, ";")
	media = strings.trim_space(media)
	return(
		strings.equal_fold(media, "text/markdown") ||
		strings.equal_fold(media, "text/x-markdown") \
	)
}

find_first_tag :: proc(doc: ^Document, id: Node_ID, target_tag: string) -> Node_ID {
	if id == NO_NODE {
		return NO_NODE
	}
	n := &doc.nodes[id]
	if n.kind == .Element && n.tag == target_tag {
		return id
	}
	child := n.first_child
	for child != NO_NODE {
		if found := find_first_tag(doc, child, target_tag); found != NO_NODE {
			return found
		}
		child = doc.nodes[child].next
	}
	return NO_NODE
}

@(private = "file")
has_visible_text_bytes :: proc(doc: ^Document, id: Node_ID, min_bytes: int) -> bool {
	count := 0
	return count_text_bytes_bounded(doc, id, min_bytes, &count, skip_hidden = true)
}

has_at_least_text_bytes :: proc(doc: ^Document, id: Node_ID, min_bytes: int) -> bool {
	count := 0
	return count_text_bytes_bounded(doc, id, min_bytes, &count, skip_hidden = false)
}

@(private = "file")
count_text_bytes_bounded :: proc(
	doc: ^Document,
	id: Node_ID,
	limit: int,
	count: ^int,
	skip_hidden: bool,
) -> bool {
	if id == NO_NODE {
		return false
	}
	n := &doc.nodes[id]
	switch n.kind {
	case .Text:
		for c in transmute([]u8)n.tag {
			if c != ' ' && c != '\t' && c != '\n' && c != '\r' && c != '\f' {
				count^ += 1
				if count^ >= limit {
					return true
				}
			}
		}
	case .Element, .Document:
		if skip_hidden && n.kind == .Element && is_noise_or_hidden_element(doc, id) {
			return false
		}
		for child := n.first_child; child != NO_NODE; child = doc.nodes[child].next {
			if count_text_bytes_bounded(doc, child, limit, count, skip_hidden) {
				return true
			}
		}
	case .Comment:
	}
	return false
}

@(private = "file")
find_single_article :: proc(doc: ^Document, id: Node_ID) -> (found: Node_ID, count: int) {
	found = NO_NODE
	find_articles_walk(doc, id, &found, &count, require_h1 = false)
	if count == 1 {
		if !has_at_least_text_bytes(doc, found, MAIN_MIN_TEXT_BYTES) {
			return NO_NODE, 0
		}
		return found, 1
	}
	if count > 1 {
		h1_art: Node_ID = NO_NODE
		h1_count := 0
		find_articles_walk(doc, id, &h1_art, &h1_count, require_h1 = true)
		if h1_count == 1 && has_at_least_text_bytes(doc, h1_art, MAIN_MIN_TEXT_BYTES) {
			return h1_art, 1
		}
	}
	return found, count
}

@(private = "file")
find_articles_walk :: proc(
	doc: ^Document,
	id: Node_ID,
	found: ^Node_ID,
	count: ^int,
	require_h1: bool,
) {
	if id == NO_NODE || count^ > 1 {
		return
	}
	n := &doc.nodes[id]
	if n.kind == .Element && n.tag == "article" {
		if !require_h1 || find_first_tag(doc, id, "h1") != NO_NODE {
			found^ = id
			count^ += 1
		}
		return
	}
	for child := n.first_child; child != NO_NODE && count^ <= 1; child = doc.nodes[child].next {
		find_articles_walk(doc, child, found, count, require_h1)
	}
}

strip_article_chrome :: proc(doc: ^Document, root: Node_ID) {
	if root == NO_NODE {
		return
	}
	root_parent := doc.nodes[root].parent
	child := doc.nodes[root].first_child
	for child != NO_NODE {
		next := doc.nodes[child].next
		if doc.nodes[child].kind == .Element {
			if doc.nodes[child].tag == "input" && is_search_input(doc, child) {
				remove_search_widget_ancestor(doc, child)
			} else if is_article_chrome(doc, child) {
				node_remove(doc, child)
			} else {
				strip_article_chrome(doc, child)
			}
			if root_parent != NO_NODE && doc.nodes[root].parent == NO_NODE {
				return
			}
		}
		child = next
	}
}

@(private = "file")
Meta_Field :: enum {
	title,
	author,
	description,
	published,
	site,
	domain,
	language,
	image,
	favicon,
	url,
}

@(private = "file")
populate_url_meta :: proc(meta: ^[Meta_Field]string) {
	u := meta^[.url]
	if len(u) == 0 {
		return
	}
	scheme, host, _, _, _ := net.split_url(u, context.temp_allocator)
	if len(host) > 0 {
		clean_host := strings.trim_prefix(host, "www.")
		if len(meta^[.domain]) == 0 {
			meta^[.domain] = clean_host
		}
		if len(meta^[.site]) == 0 {
			if equal_any_fold(clean_host, "x.com", "twitter.com") {
				meta^[.site] = "X"
			} else if len(clean_host) > 0 {
				meta^[.site] = clean_host
			}
		}
		if len(meta^[.favicon]) == 0 && (scheme == "http" || scheme == "https") {
			meta^[.favicon] = fmt.tprintf("%s://%s/favicon.ico", scheme, host)
		}
	}
}

@(private = "file")
extract_document_meta :: proc(doc: ^Document, base_url: string) -> [Meta_Field]string {
	meta: [Meta_Field]string
	meta[.url] = strings.trim_space(base_url)
	extract_metadata_walk(doc, doc_root(doc), &meta)
	if !has_alnum_content(meta[.author]) {
		meta[.author] = ""
	}
	if len(meta[.author]) == 0 && len(meta[.url]) > 0 {
		if handle := x_handle_from_url(meta[.url]); len(handle) > 0 {
			meta[.author] = handle
		}
	}
	cleaned_title, detected_site := clean_title_and_site(meta[.title], meta[.site])
	meta[.title] = cleaned_title
	if len(meta[.site]) == 0 && len(detected_site) > 0 {
		meta[.site] = detected_site
	}
	if len(meta[.site]) == 0 &&
	   len(meta[.author]) > 0 &&
	   strings.index_byte(meta[.author], ',') < 0 {
		meta[.site] = meta[.author]
	}
	resolve_base := len(base_url) > 0 ? base_url : meta[.url]
	if len(meta[.image]) > 0 && len(resolve_base) > 0 {
		meta[.image] = resolve_url(resolve_base, meta[.image], context.temp_allocator)
	}
	if len(meta[.favicon]) > 0 && len(resolve_base) > 0 {
		meta[.favicon] = resolve_url(resolve_base, meta[.favicon], context.temp_allocator)
	}
	populate_url_meta(&meta)
	return meta
}

@(private = "file")
finalize_extracted_md :: proc(
	doc: ^Document,
	opts: Extract_Options,
	body: string,
	smeta: Struct_Meta,
	allocator := context.allocator,
) -> string {
	trimmed := strings.trim_right(body, "\n")
	if opts.format == .md && !opts.frontmatter {
		b := strings.builder_make(0, len(trimmed) + 1, allocator)
		strings.write_string(&b, trimmed)
		if len(trimmed) > 0 {
			strings.write_byte(&b, '\n')
		}
		return strings.to_string(b)
	}
	meta := extract_document_meta(doc, opts.base_url)
	if len(smeta.title) > 0 {
		meta[.title] = smeta.title
	}
	if len(smeta.author) > 0 {
		meta[.author] = smeta.author
	}
	if len(smeta.site) > 0 {
		meta[.site] = smeta.site
	}
	if len(smeta.published) > 0 {
		meta[.published] = smeta.published
	}
	if len(smeta.url) > 0 {
		meta[.url] = smeta.url
		populate_url_meta(&meta)
	}
	return emit_md_or_json(meta, trimmed, opts, allocator)
}

@(private = "file")
emit_md_or_json :: proc(
	meta: [Meta_Field]string,
	md_body: string,
	opts: Extract_Options,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, len(md_body) + 512, allocator)
	if opts.format == .json {
		write_json_result(&b, meta, count_words(md_body), md_body)
		return strings.to_string(b)
	}
	if opts.frontmatter {
		write_yaml_frontmatter(&b, meta, count_words(md_body))
	}
	strings.write_string(&b, md_body)
	if strings.builder_len(b) > 0 {
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

@(private = "file", rodata)
META_KEYS := [Meta_Field]string {
	.title       = "title",
	.author      = "author",
	.description = "description",
	.published   = "published",
	.site        = "site",
	.domain      = "domain",
	.language    = "language",
	.image       = "image",
	.favicon     = "favicon",
	.url         = "url",
}

@(private = "file")
write_yaml_frontmatter :: proc(b: ^strings.Builder, meta: [Meta_Field]string, word_count: int) {
	if meta == {} && word_count == 0 {
		return
	}
	strings.write_string(b, "---\n")
	for val, field in meta {
		write_yaml_field(b, META_KEYS[field], val)
	}
	if word_count > 0 {
		fmt.sbprintf(b, "word_count: %d\n", word_count)
	}
	strings.write_string(b, "---\n\n")
}

@(private = "file")
write_json_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case '\b':
			strings.write_string(b, "\\b")
		case '\f':
			strings.write_string(b, "\\f")
		case:
			if c < 0x20 {
				fmt.sbprintf(b, "\\u%04x", c)
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private = "file")
write_json_result :: proc(
	b: ^strings.Builder,
	meta: [Meta_Field]string,
	word_count: int,
	content: string,
) {
	strings.write_byte(b, '{')
	for val, field in meta {
		if field != .title {
			strings.write_byte(b, ',')
		}
		strings.write_byte(b, '"')
		strings.write_string(b, META_KEYS[field])
		strings.write_string(b, "\":")
		write_json_string(b, val)
	}
	fmt.sbprintf(b, ",\"wordCount\":%d,\"content\":", word_count)
	write_json_string(b, content)
	strings.write_string(b, "}\n")
}

@(private = "file")
strip_duplicate_h1 :: proc(doc: ^Document, target: Node_ID, title: string) {
	h1 := find_first_tag(doc, target, "h1")
	if h1 == NO_NODE {
		return
	}
	// Remove adjacent date/byline metadata sibling right after h1 before removing h1
	remove_h1_metadata_sibling(doc, h1)
	h1_text := strings.trim_space(collect_raw_text(doc, h1, true, context.temp_allocator))
	if len(h1_text) == 0 {
		return
	}
	if strings.equal_fold(h1_text, title) ||
	   contains_fold(title, h1_text) ||
	   contains_fold(h1_text, title) {
		node_remove(doc, h1)
	}
}

@(private = "file")
extract_metadata_walk :: proc(doc: ^Document, id: Node_ID, meta: ^[Meta_Field]string) {
	if id == NO_NODE {
		return
	}
	n := &doc.nodes[id]
	if n.kind == .Element {
		switch n.tag {
		case "html":
			if len(meta[.language]) == 0 {
				if lang, ok := elem_attr(doc, id, "lang"); ok {
					if clean := normalize_lang_tag(lang); len(clean) > 0 {
						meta[.language] = clean
					}
				}
			}
		case "title":
			if len(meta[.title]) == 0 {
				meta[.title] = node_text_trimmed(doc, id)
			}
			return
		case "meta":
			content := strings.trim_space(elem_attr(doc, id, "content") or_else "")
			key := strings.trim_space(
				elem_attr(doc, id, "property") or_else (elem_attr(
						doc,
						id,
						"name",
					) or_else (elem_attr(doc, id, "itemprop") or_else "")),
			)
			if len(content) == 0 || len(key) == 0 {
				return
			}
			if equal_any_fold(key, "og:title", "twitter:title") {
				if len(meta[.title]) == 0 ||
				   len(content) * 2 >= len(meta[.title]) ||
				   count_words(content) >= 4 {
					meta[.title] = content
				}
				return
			}
			if len(meta[.language]) == 0 && equal_any_fold(key, "content-language", "og:locale") {
				if clean := normalize_lang_tag(content); len(clean) > 0 {
					meta[.language] = clean
				}
				return
			}
			Meta_Rule :: struct {
				key:   string,
				field: Meta_Field,
			}
			@(rodata, static)
			META_RULES := [?]Meta_Rule {
				{"author", .author},
				{"article:author", .author},
				{"description", .description},
				{"og:description", .description},
				{"twitter:description", .description},
				{"article:published_time", .published},
				{"datePublished", .published},
				{"pubdate", .published},
				{"publish_date", .published},
				{"date", .published},
				{"og:site_name", .site},
				{"og:image", .image},
				{"twitter:image", .image},
				{"sailthru.image.full", .image},
				{"og:image:favicon", .favicon},
				{"og:url", .url},
			}
			for rule in META_RULES {
				if len(meta[rule.field]) == 0 && strings.equal_fold(key, rule.key) {
					if rule.field == .author && strings.contains(content, "://") {
						return
					}
					meta[rule.field] = content
					return
				}
			}
			return
		case "link":
			if rel, ok := elem_attr(doc, id, "rel"); ok {
				rel_t := strings.trim_space(rel)
				if href, hok := elem_attr(doc, id, "href"); hok {
					href_t := strings.trim_space(href)
					if len(href_t) > 0 {
						if len(meta[.url]) == 0 && strings.equal_fold(rel_t, "canonical") {
							meta[.url] = href_t
						} else if equal_any_fold(rel_t, "icon", "shortcut icon") {
							if len(meta[.favicon]) == 0 ||
							   contains_fold(meta[.favicon], "apple-touch") {
								meta[.favicon] = href_t
							}
						} else if len(meta[.favicon]) == 0 &&
						   strings.equal_fold(rel_t, "apple-touch-icon") {
							meta[.favicon] = href_t
						}
					}
				}
			}
			return
		case "time":
			if len(meta[.published]) == 0 {
				if dt, ok := elem_attr(doc, id, "datetime"); ok {
					meta[.published] = strings.trim_space(dt)
				}
			}
		case "a":
			if len(meta[.author]) == 0 {
				if rel, ok := elem_attr(doc, id, "rel"); ok {
					it := rel
					for tok in strings.fields_iterator(&it) {
						if strings.equal_fold(tok, "author") {
							txt := strings.trim_space(
								collect_raw_text(doc, id, true, context.temp_allocator),
							)
							if len(txt) > 0 && !strings.contains(txt, "://") {
								meta[.author] = txt
							}
							return
						}
					}
				}
			}
		case "body":
			if len(meta[.published]) > 0 && len(meta[.author]) > 0 {
				return
			}
		case "script":
			if typ, ok := elem_attr(doc, id, "type"); ok {
				media, _, _ := strings.partition(typ, ";")
				if strings.equal_fold(strings.trim_space(media), "application/ld+json") {
					if child := n.first_child; child != NO_NODE && doc.nodes[child].kind == .Text {
						extract_jsonld_metadata(doc.nodes[child].tag, meta)
					}
				}
			}
			return
		case "style", "template", "svg", "pre", "code", "table", "ul", "ol", "blockquote", "math":
			return
		}
	}
	child := n.first_child
	for child != NO_NODE {
		extract_metadata_walk(doc, child, meta)
		child = doc.nodes[child].next
	}
}

@(private = "file")
find_base_href :: proc(doc: ^Document) -> string {
	head := find_first_tag(doc, doc_root(doc), "head")
	if head == NO_NODE {
		return ""
	}
	base := find_first_tag(doc, head, "base")
	if base == NO_NODE {
		return ""
	}
	href, _ := elem_attr(doc, base, "href")
	return strings.trim_space(href)
}

@(private = "file")
extract_jsonld_metadata :: proc(raw: string, meta: ^[Meta_Field]string) {
	if len(meta[.title]) == 0 {
		meta[.title] = json_find_string_field(raw, "\"headline\"")
	}
	if len(meta[.published]) == 0 {
		meta[.published] = json_find_string_field(raw, "\"datePublished\"")
	}
	if len(meta[.description]) == 0 {
		meta[.description] = json_find_string_field(raw, "\"description\"")
	}
	if len(meta[.author]) == 0 {
		if v := json_find_string_or_nested(raw, "\"author\"", "\"name\"");
		   len(v) > 0 && !strings.contains(v, "://") {
			meta[.author] = v
		}
	}
	if len(meta[.language]) == 0 {
		if v := json_find_string_field(raw, "\"inLanguage\""); len(v) > 0 {
			if clean := normalize_lang_tag(v); len(clean) > 0 {
				meta[.language] = clean
			}
		}
	}
	if len(meta[.image]) == 0 {
		if v := json_find_string_or_nested(raw, "\"image\"", "\"url\""); len(v) > 0 {
			meta[.image] = v
		}
	}
}

@(private = "file")
json_find_string_or_nested :: proc(raw: string, field_key: string, nested_key: string) -> string {
	val_idx := json_value_start(raw, field_key)
	if val_idx < 0 {
		return ""
	}
	switch raw[val_idx] {
	case '"':
		return strings.trim_space(json_read_string(raw, val_idx, context.temp_allocator))
	case '{', '[':
		return json_find_string_field(raw[val_idx:], nested_key)
	}
	return ""
}

@(private = "file")
json_find_string_field :: proc(raw: string, quoted_key: string) -> string {
	rest := raw
	for len(rest) > 0 {
		val_idx := json_value_start(rest, quoted_key)
		if val_idx < 0 {
			return ""
		}
		if rest[val_idx] == '"' {
			return strings.trim_space(json_read_string(rest, val_idx, context.temp_allocator))
		}
		rest = rest[val_idx:]
	}
	return ""
}

@(private = "file")
skip_json_ws :: proc(s: string, i: int) -> int {
	idx := i
	for idx < len(s) {
		switch s[idx] {
		case ' ', '\t', '\n', '\r':
			idx += 1
		case:
			return idx
		}
	}
	return idx
}

@(private = "file")
json_value_start :: proc(s: string, quoted_key: string) -> int {
	offset := 0
	for offset < len(s) {
		pos := strings.index(s[offset:], quoted_key)
		if pos < 0 {
			return -1
		}
		i := skip_json_ws(s, offset + pos + len(quoted_key))
		if i < len(s) && s[i] == ':' {
			if val := skip_json_ws(s, i + 1); val < len(s) {
				return val
			}
		}
		offset += pos + len(quoted_key)
	}
	return -1
}

@(private = "file")
json_read_string :: proc(s: string, start: int, allocator := context.allocator) -> string {
	if start >= len(s) || s[start] != '"' {
		return ""
	}
	rest := s[start + 1:]
	if rel := strings.index_any(rest, "\"\\"); rel >= 0 && rest[rel] == '"' {
		return rest[:rel]
	}
	b := strings.builder_make(0, 64, allocator)
	j := start + 1
	for j < len(s) && s[j] != '"' {
		if s[j] == '\\' && j + 1 < len(s) {
			j += 1
			switch s[j] {
			case '"', '\\', '/':
				strings.write_byte(&b, s[j])
			case 'n':
				strings.write_byte(&b, '\n')
			case 'r':
				strings.write_byte(&b, '\r')
			case 't':
				strings.write_byte(&b, '\t')
			case:
				strings.write_byte(&b, s[j])
			}
		} else {
			strings.write_byte(&b, s[j])
		}
		j += 1
	}
	return strings.to_string(b)
}

@(private = "file")
has_alnum_content :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		b := s[i]
		if b >= 0x80 ||
		   (b >= '0' && b <= '9') ||
		   (b >= 'A' && b <= 'Z') ||
		   (b >= 'a' && b <= 'z') {
			return true
		}
	}
	return false
}

@(private = "file")
normalize_lang_tag :: proc(raw: string) -> string {
	t := strings.trim_space(raw)
	if len(t) == 0 || len(t) > 16 {
		return ""
	}
	if strings.index_byte(t, '_') < 0 {
		return t
	}
	replaced, _ := strings.replace_all(t, "_", "-", context.temp_allocator)
	return replaced
}

@(private = "file")
x_handle_from_url :: proc(u: string) -> string {
	low := strings.to_lower(u, context.temp_allocator)
	for host in ([?]string{"x.com/", "twitter.com/"}) {
		if idx := strings.index(low, host); idx >= 0 {
			rest := u[idx + len(host):]
			user, sep, after := strings.partition(rest, "/")
			if len(sep) > 0 &&
			   len(user) > 0 &&
			   !strings.equal_fold(user, "i") &&
			   strings.has_prefix(strings.to_lower(after, context.temp_allocator), "status/") {
				return strings.concatenate({"@", user}, context.temp_allocator)
			}
		}
	}
	return ""
}

equal_any_fold_slice :: proc(s: string, candidates: []string) -> bool {
	for c in candidates {
		if len(s) == len(c) && strings.equal_fold(s, c) {
			return true
		}
	}
	return false
}

equal_any_fold :: #force_inline proc(s: string, candidates: ..string) -> bool {
	return equal_any_fold_slice(s, candidates)
}

write_yaml_field :: proc(b: ^strings.Builder, key: string, val: string) {
	if len(val) == 0 {
		return
	}
	strings.write_string(b, key)
	strings.write_string(b, ": ")
	needs_quote := false
	for i in 0 ..< len(val) {
		c := val[i]
		if c < 0x20 ||
		   c == ':' ||
		   c == '#' ||
		   c == '"' ||
		   c == '\'' ||
		   c == '\\' ||
		   c == '[' ||
		   c == ']' ||
		   c == '{' ||
		   c == '}' ||
		   c == ',' ||
		   c == '&' ||
		   c == '*' ||
		   c == '?' ||
		   c == '|' ||
		   c == '>' ||
		   c == '%' ||
		   c == '@' ||
		   c == '`' {
			needs_quote = true
			break
		}
	}
	if !needs_quote && (val[0] == '-' || val[0] == ' ' || val[len(val) - 1] == ' ') {
		needs_quote = true
	}
	if !needs_quote {
		strings.write_string(b, val)
		strings.write_byte(b, '\n')
		return
	}
	strings.write_byte(b, '"')
	for i in 0 ..< len(val) {
		c := val[i]
		switch c {
		case '\\':
			strings.write_string(b, "\\\\")
		case '"':
			strings.write_string(b, "\\\"")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c >= 0x20 {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_string(b, "\"\n")
}

@(private = "file")
is_article_chrome :: proc(doc: ^Document, id: Node_ID) -> bool {
	n := &doc.nodes[id]
	switch n.tag {
	case "nav", "footer", "form", "button":
		return true
	case "aside":
		if is_footnote_element(doc, id) {
			return false
		}
		if cls, ok := elem_attr(doc, id, "class"); ok && contains_fold(cls, "callout") {
			return false
		}
		return true
	case "header":
		return find_first_tag(doc, id, "h1") == NO_NODE
	}
	if contains_fold(n.tag, "breadcrumb") {
		return true
	}
	if n.attr_count == 0 {
		return false
	}
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "role":
			r := strings.trim_space(a.value)
			if equal_any_fold(
				r,
				"navigation",
				"banner",
				"complementary",
				"contentinfo",
				"search",
				"searchbox",
				"listbox",
			) {
				return true
			}
			if strings.equal_fold(r, "dialog") {
				return !has_at_least_text_bytes(doc, id, MAIN_MIN_TEXT_BYTES)
			}
		case "aria-label":
			if any_contains_fold(a.value, "voiceover", "audio player") {
				return true
			}
		case "class":
			@(rodata, static)
			CHROME_CLASSES := [?]string {
				"nocontent",
				"sidebar",
				"sidebar-left",
				"sidebar-right",
				"toc-panel",
				"related-posts",
				"related-articles",
				"author-list",
				"author-bio",
				"share-buttons",
				"social-share",
				"newsletter-signup",
				"nav-prev",
				"nav-next",
				"site-body-left-column",
				"site-body-right-column",
				"top-comment",
				"invisible",
				"detailed-status__meta",
				"status__action-bar",
				"account__avatar",
				"bcrumb",
				"breadcrumb",
				"breadcrumbs",
				"backlinks",
				"graph-view-outer",
				"site-footer",
				"promo-banner",
				"chakra-linkbox",
				"ad-zone",
				"ad-unit",
				"ad-slot",
				"ad-container",
				"advertisement",
				"nav-panel",
				"center-logo",
				"updates-dismiss",
				"mw-editsection",
				"infobox",
				"navbox",
				"catlinks",
				"mw-jump-link",
				"mw-indicators",
				"printfooter",
				"mw-cite-backlink",
				"gmail_quote",
				"gmail_attr",
				"gmail_extra",
				"adL",
				"adm",
				"a6S",
				"ajR",
				"ajT",
				"h5",
			}
			it := a.value
			for tok in strings.fields_iterator(&it) {
				if equal_any_fold_slice(tok, CHROME_CLASSES[:]) {
					return true
				}
			}
		case "data-testid":
			if equal_any_fold(
				a.value,
				"avatar-link",
				"github-avatar",
				"comment-header-right-side-items",
			) {
				return true
			}
		case "id":
			elem_id := strings.trim_space(a.value)
			if any_contains_fold(elem_id, "sidebar", "side-bar") ||
			   equal_any_fold(
				   elem_id,
				   "section-footer",
				   "footer",
				   "pagination",
				   "siteSub",
				   "mw-navigation",
				   "catlinks",
			   ) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_search_input :: proc(doc: ^Document, id: Node_ID) -> bool {
	typ := strings.trim_space(elem_attr(doc, id, "type") or_else "")
	role := strings.trim_space(elem_attr(doc, id, "role") or_else "")
	return strings.equal_fold(typ, "search") || equal_any_fold(role, "searchbox", "combobox")
}

@(private = "file")
remove_search_widget_ancestor :: proc(doc: ^Document, input_id: Node_ID) {
	target := input_id
	p := doc.nodes[input_id].parent
	for _ in 0 ..< 3 {
		if p == NO_NODE {
			break
		}
		pt := doc.nodes[p].tag
		if (pt != "div" && pt != "section") ||
		   has_at_least_text_bytes(doc, p, MAIN_MIN_TEXT_BYTES) {
			break
		}
		target = p
		p = doc.nodes[p].parent
	}
	node_remove(doc, target)
}

@(private = "file")
find_article_class_container :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	if id == NO_NODE {
		return NO_NODE
	}
	n := &doc.nodes[id]
	if n.kind == .Element && n.attr_count > 0 {
		for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
			switch a.name {
			case "data-testid":
				if a.value == "issue-viewer-issue-container" {
					return id
				}
			case "class":
				has_body := false
				has_markup := false
				it := a.value
				for tok in strings.fields_iterator(&it) {
					if tok == "body" {
						has_body = true
					} else if tok == "markup" {
						has_markup = true
					} else {
						@(rodata, static)
						ARTICLE_CLASSES := [?]string {
							"article-content",
							"js-article-content",
							"article-text",
							"single_post__content",
							"mw-parser-output",
							"post-content",
							"entry-content",
							"markdown-preview-view",
						}
						if equal_any_fold_slice(tok, ARTICLE_CLASSES[:]) &&
						   has_at_least_text_bytes(doc, id, MAIN_MIN_TEXT_BYTES) {
							return id
						}
					}
				}
				if n.tag == "div" && has_body && has_markup {
					return id
				}
			}
		}
	}
	child := n.first_child
	for child != NO_NODE {
		if found := find_article_class_container(doc, child); found != NO_NODE {
			return found
		}
		child = doc.nodes[child].next
	}
	return NO_NODE
}

has_class_token :: #force_inline proc(doc: ^Document, id: Node_ID, wanted: string) -> bool {
	cls, ok := elem_attr(doc, id, "class")
	return ok && has_whitespace_token(cls, wanted)
}

find_by_attr :: proc(doc: ^Document, id: Node_ID, attr_name: string, val: string) -> Node_ID {
	if id == NO_NODE {
		return NO_NODE
	}
	n := &doc.nodes[id]
	if n.kind == .Element {
		if got, ok := elem_attr(doc, id, attr_name); ok && got == val {
			return id
		}
	}
	child := n.first_child
	for child != NO_NODE {
		if found := find_by_attr(doc, child, attr_name, val); found != NO_NODE {
			return found
		}
		child = doc.nodes[child].next
	}
	return NO_NODE
}

@(private = "file")
strip_trailing_link_sections :: proc(doc: ^Document, target: Node_ID) {
	if target == NO_NODE {
		return
	}
	child := doc.nodes[target].last_child
	for child != NO_NODE {
		prev := doc.nodes[child].prev
		n := &doc.nodes[child]
		if (n.kind == .Text && len(strings.trim_space(n.tag)) == 0) ||
		   (n.kind == .Element && (n.tag == "hr" || n.tag == "br")) {
			child = prev
			continue
		}
		if n.kind == .Element && n.tag == "section" {
			total_b, link_b := count_link_density(doc, child, false)
			if total_b > 0 && link_b * 100 >= total_b * 70 {
				node_remove(doc, child)
				child = prev
				continue
			}
		}
		break
	}
}

count_link_density :: proc(
	doc: ^Document,
	id: Node_ID,
	in_link := false,
) -> (
	total: int,
	linked: int,
) {
	if id == NO_NODE {
		return 0, 0
	}
	n := &doc.nodes[id]
	switch n.kind {
	case .Text:
		for i in 0 ..< len(n.tag) {
			c := n.tag[i]
			if c > ' ' {
				total += 1
				if in_link {
					linked += 1
				}
			}
		}
	case .Element, .Document:
		now_link := in_link || (n.kind == .Element && n.tag == "a")
		child := n.first_child
		for child != NO_NODE {
			ct, cl := count_link_density(doc, child, now_link)
			total += ct
			linked += cl
			child = doc.nodes[child].next
		}
	case .Comment:
	}
	return total, linked
}

@(private = "file")
extract_bbcode_data_md :: proc(
	doc: ^Document,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	cfg := find_by_attr(doc, doc_root(doc), "id", "application_config")
	if cfg == NO_NODE {
		return "", {}
	}
	raw, ok := elem_attr(doc, cfg, "data-partnereventstore")
	if !ok || len(raw) == 0 {
		return "", {}
	}
	body := json_find_string_field(raw, "\"body\"")
	if len(body) == 0 {
		return "", {}
	}
	title := json_find_string_field(raw, "\"headline\"")
	if len(title) == 0 {
		title = json_find_string_field(raw, "\"event_name\"")
	}
	author := ""
	if graw, gok := elem_attr(doc, cfg, "data-groupvanityinfo"); gok {
		author = json_find_string_field(graw, "\"group_name\"")
	}
	b := strings.builder_make(0, len(body) + 64, allocator)
	write_bbcode_as_markdown(&b, body)
	strings.write_byte(&b, '\n')
	return strings.to_string(
		b,
	), Struct_Meta{title = title, author = author, url = strings.trim_space(base_url)}
}

@(private = "file")
write_bbcode_as_markdown :: proc(b: ^strings.Builder, s: string) {
	i := 0
	for i < len(s) {
		if s[i] == '[' {
			if close := strings.index_byte(s[i + 1:], ']'); close >= 0 {
				tag := s[i + 1:i + 1 + close]
				i += close + 2
				low := strings.to_lower(tag, context.temp_allocator)
				if low == "p" || low == "/p" {
					if strings.builder_len(b^) > 0 && b.buf[len(b.buf) - 1] != '\n' {
						strings.write_string(b, "\n\n")
					}
					continue
				}
				if strings.has_prefix(low, "url=") {
					href := strings.trim(tag[4:], "\"")
					if end := strings.index(
						strings.to_lower(s[i:], context.temp_allocator),
						"[/url]",
					); end >= 0 {
						label := s[i:i + end]
						i += end + len("[/url]")
						strings.write_byte(b, '[')
						strings.write_string(b, label)
						strings.write_string(b, "](")
						strings.write_string(b, href)
						strings.write_byte(b, ')')
						continue
					}
				}
				if strings.has_prefix(low, "previewyoutube=") {
					vid := strings.trim(tag[len("previewyoutube="):], "\"")
					if semi := strings.index_byte(vid, ';'); semi >= 0 {
						vid = vid[:semi]
					}
					if end := strings.index(
						strings.to_lower(s[i:], context.temp_allocator),
						"[/previewyoutube]",
					); end >= 0 {
						i += end + len("[/previewyoutube]")
					}
					if len(vid) > 0 {
						strings.write_string(b, "![](https://www.youtube.com/watch?v=")
						strings.write_string(b, vid)
						strings.write_string(b, ")\n")
					}
					continue
				}
				if low == "b" || low == "/b" {
					strings.write_string(b, "**")
					continue
				}
				if low == "i" || low == "/i" {
					strings.write_byte(b, '*')
					continue
				}
				continue
			}
		}
		strings.write_byte(b, s[i])
		i += 1
	}
}

@(private = "file")
find_external_footnotes :: proc(doc: ^Document, id: Node_ID, exclude: Node_ID) -> Node_ID {
	if id == NO_NODE || id == exclude {
		return NO_NODE
	}
	n := &doc.nodes[id]
	if n.kind == .Element && is_footnote_element(doc, id) {
		return id
	}
	child := n.first_child
	for child != NO_NODE {
		if found := find_external_footnotes(doc, child, exclude); found != NO_NODE {
			return found
		}
		child = doc.nodes[child].next
	}
	return NO_NODE
}
