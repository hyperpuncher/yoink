package yoink

import "core:fmt"
import "core:strings"

Output_Format :: enum {
	md,
	html,
}

MAIN_MIN_TEXT_BYTES :: 200

Extract_Options :: struct {
	format:       Output_Format,
	css_selector: string,
	base_url:     string,
	content_type: string,
	full:         bool,
	article:      bool,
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
	if is_markdown_content_type(opts.content_type) &&
	   len(opts.css_selector) == 0 &&
	   opts.format != .html {
		if opts.raw {
			return strings.clone(body, allocator), ""
		}
		return strip_invisible_chars(body, allocator), ""
	}

	doc := parse_html(body, allocator)
	defer doc_destroy(&doc)

	root := doc_root(&doc)
	if !opts.raw {
		if body_node := doc_body(&doc); body_node != NO_NODE {
			root = body_node
		}
		sanitize_dom(&doc, root)
	}

	single_target: [1]Node_ID
	targets: []Node_ID
	if len(opts.css_selector) > 0 {
		selected, sel_err := select_nodes(&doc, root, opts.css_selector, context.temp_allocator)
		if sel_err != .None {
			return "", fmt.aprintf(
				"invalid CSS selector: %s",
				opts.css_selector,
				allocator = allocator,
			)
		}
		targets = selected[:]
	} else {
		target := root
		if !opts.raw && !opts.full {
			if main_node := find_first_tag(&doc, root, "main"); main_node != NO_NODE {
				if has_at_least_text_bytes(&doc, main_node, MAIN_MIN_TEXT_BYTES) {
					target = main_node
				}
			}
			if opts.article {
				if art, count := find_single_article(&doc, target); count == 1 {
					target = art
				}
			}
		}
		if opts.article && !opts.raw {
			strip_article_chrome(&doc, target)
		}
		single_target[0] = target
		targets = single_target[:]
	}

	if len(targets) == 0 {
		return "", ""
	}

	sanitize := !opts.raw
	if len(targets) == 1 {
		switch opts.format {
		case .md:
			return node_to_markdown(&doc, targets[0], opts.base_url, sanitize, allocator), ""
		case .html:
		}
	}

	b := strings.builder_make(0, 4096, allocator)
	html_b: strings.Builder
	if opts.format == .html {
		html_b = strings.builder_make(0, 2048, context.temp_allocator)
	}
	for target, idx in targets {
		if idx > 0 {
			if opts.format == .md {
				strings.write_string(&b, "\n\n")
			} else {
				strings.write_byte(&b, '\n')
			}
		}
		switch opts.format {
		case .md:
			chunk := node_to_markdown(
				&doc,
				target,
				opts.base_url,
				sanitize,
				context.temp_allocator,
			)
			strings.write_string(&b, strings.trim_right(chunk, "\n"))
		case .html:
			strings.builder_reset(&html_b)
			serialize_html(&doc, target, &html_b)
			raw_html := strings.to_string(html_b)
			if sanitize {
				strings.write_string(&b, strip_invisible_chars(raw_html, context.temp_allocator))
			} else {
				strings.write_string(&b, raw_html)
			}
		}
	}

	if strings.builder_len(b) > 0 {
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b), ""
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

@(private = "file")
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
has_at_least_text_bytes :: proc(doc: ^Document, id: Node_ID, min_bytes: int) -> bool {
	count := 0
	return count_text_bytes_bounded(doc, id, min_bytes, &count)
}

@(private = "file")
count_text_bytes_bounded :: proc(doc: ^Document, id: Node_ID, limit: int, count: ^int) -> bool {
	if id == NO_NODE {
		return false
	}
	n := &doc.nodes[id]
	switch n.kind {
	case .Text:
		t := n.tag
		for i in 0 ..< len(t) {
			c := t[i]
			if c != ' ' && c != '\t' && c != '\n' && c != '\r' && c != '\f' {
				count^ += 1
				if count^ >= limit {
					return true
				}
			}
		}
	case .Element, .Document:
		child := n.first_child
		for child != NO_NODE {
			if count_text_bytes_bounded(doc, child, limit, count) {
				return true
			}
			child = doc.nodes[child].next
		}
	case .Comment:
	}
	return false
}

@(private = "file")
find_single_article :: proc(doc: ^Document, id: Node_ID) -> (found: Node_ID, count: int) {
	found = NO_NODE
	find_articles_walk(doc, id, &found, &count)
	return found, count
}

@(private = "file")
find_articles_walk :: proc(doc: ^Document, id: Node_ID, found: ^Node_ID, count: ^int) {
	if id == NO_NODE || count^ > 1 {
		return
	}
	n := &doc.nodes[id]
	if n.kind == .Element && n.tag == "article" {
		if has_at_least_text_bytes(doc, id, MAIN_MIN_TEXT_BYTES) {
			found^ = id
			count^ += 1
		}
		return
	}
	child := n.first_child
	for child != NO_NODE {
		find_articles_walk(doc, child, found, count)
		if count^ > 1 {
			return
		}
		child = doc.nodes[child].next
	}
}

@(private = "file")
strip_article_chrome :: proc(doc: ^Document, root: Node_ID) {
	if root == NO_NODE {
		return
	}
	child := doc.nodes[root].first_child
	for child != NO_NODE {
		next := doc.nodes[child].next
		if doc.nodes[child].kind == .Element {
			if is_article_chrome(doc, child) {
				node_remove(doc, child)
			} else {
				strip_article_chrome(doc, child)
			}
		}
		child = next
	}
}

@(private = "file")
is_article_chrome :: proc(doc: ^Document, id: Node_ID) -> bool {
	n := &doc.nodes[id]
	switch n.tag {
	case "nav", "aside", "footer", "form", "button":
		return true
	case "header":
		return find_first_tag(doc, id, "h1") == NO_NODE
	}
	if role, ok := elem_attr(doc, id, "role"); ok {
		r := strings.trim_space(role)
		if strings.equal_fold(r, "navigation") ||
		   strings.equal_fold(r, "banner") ||
		   strings.equal_fold(r, "complementary") ||
		   strings.equal_fold(r, "contentinfo") ||
		   strings.equal_fold(r, "search") ||
		   strings.equal_fold(r, "dialog") {
			return true
		}
	}
	return false
}
