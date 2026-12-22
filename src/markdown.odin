package yoink

import "core:fmt"
import "core:net"
import "core:strings"

MD_Writer :: struct {
	doc:           ^Document,
	buf:           strings.Builder,
	base_url:      string,
	sanitize:      bool,
	inline_only:   bool,
	in_table_cell: bool,
	in_heading:    bool,
	list_depth:    int,
	pending_space: bool,
	newline_count: int,
}

node_to_markdown :: proc(
	doc: ^Document,
	id: Node_ID,
	base_url: string,
	sanitize: bool,
	allocator := context.allocator,
) -> string {
	w := MD_Writer {
		doc           = doc,
		buf           = strings.builder_make(0, 4096, allocator),
		base_url      = base_url,
		sanitize      = sanitize,
		newline_count = 2,
	}
	emit_node(&w, id)
	return finish_writer(&w)
}

@(private = "file")
finish_writer :: proc(w: ^MD_Writer) -> string {
	for len(w.buf.buf) > 0 {
		last := w.buf.buf[len(w.buf.buf) - 1]
		if last == ' ' || last == '\t' || last == '\n' || last == '\r' || last == '\f' {
			pop(&w.buf.buf)
		} else {
			break
		}
	}
	if len(w.buf.buf) == 0 {
		strings.builder_destroy(&w.buf)
		return ""
	}
	strings.write_byte(&w.buf, '\n')
	return strings.to_string(w.buf)
}

has_prefix_fold :: proc(s: string, prefix: string) -> bool {
	return len(s) >= len(prefix) && strings.equal_fold(s[:len(prefix)], prefix)
}

@(private = "file")
write_raw :: proc(w: ^MD_Writer, s: string) {
	if len(s) == 0 {
		return
	}
	if w.pending_space && w.newline_count == 0 {
		strings.write_byte(&w.buf, ' ')
	}
	w.pending_space = false
	strings.write_string(&w.buf, s)
	if s[len(s) - 1] == '\n' {
		count := 0
		for i := len(s) - 1; i >= 0 && s[i] == '\n'; i -= 1 {
			count += 1
		}
		if count == len(s) {
			w.newline_count += count
		} else {
			w.newline_count = count
		}
	} else {
		w.newline_count = 0
	}
}

@(private = "file")
ensure_newline :: proc(w: ^MD_Writer) {
	w.pending_space = false
	if strings.builder_len(w.buf) == 0 {
		return
	}
	if w.inline_only {
		w.pending_space = true
		return
	}
	if w.newline_count < 1 {
		strings.write_byte(&w.buf, '\n')
		w.newline_count = 1
	}
}

@(private = "file")
ensure_blank_line :: proc(w: ^MD_Writer) {
	w.pending_space = false
	if strings.builder_len(w.buf) == 0 {
		return
	}
	if w.inline_only {
		w.pending_space = true
		return
	}
	for w.newline_count < 2 {
		strings.write_byte(&w.buf, '\n')
		w.newline_count += 1
	}
}

@(private = "file")
write_normalized_text :: proc(w: ^MD_Writer, text: string) {
	i := 0
	n := len(text)
	prev: rune
	for i < n {
		c := text[i]
		if c < 0x80 {
			prev = 0
			if c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' {
				if strings.builder_len(w.buf) > 0 && w.newline_count == 0 {
					w.pending_space = true
				}
				i += 1
				continue
			}
			if w.sanitize && c < 0x20 {
				i += 1
				continue
			}
			if w.pending_space && w.newline_count == 0 {
				strings.write_byte(&w.buf, ' ')
				w.pending_space = false
			}
			if w.in_table_cell && c == '|' {
				strings.write_string(&w.buf, "\\|")
				w.newline_count = 0
				i += 1
				continue
			}
			start := i
			i += 1
			for i < n {
				b := text[i]
				if b < 0x21 || b >= 0x80 || (w.in_table_cell && b == '|') {
					break
				}
				i += 1
			}
			strings.write_string(&w.buf, text[start:i])
			w.newline_count = 0
			continue
		}

		// Non-ASCII UTF-8 span: decode one rune
		for r in text[i:] {
			if !w.sanitize || !should_strip_rune(r, prev) {
				if w.pending_space && w.newline_count == 0 {
					strings.write_byte(&w.buf, ' ')
					w.pending_space = false
				}
				strings.write_rune(&w.buf, r)
				w.newline_count = 0
				prev = r
			}
			// Advance past this UTF-8 sequence
			i += 1
			for i < n && (text[i] & 0xC0) == 0x80 {
				i += 1
			}
			break
		}
	}
}

@(private = "file")
emit_children :: proc(w: ^MD_Writer, id: Node_ID) {
	child := w.doc.nodes[id].first_child
	for child != NO_NODE {
		emit_node(w, child)
		child = w.doc.nodes[child].next
	}
}

@(private = "file")
emit_node :: proc(w: ^MD_Writer, id: Node_ID) {
	if id == NO_NODE {
		return
	}
	n := &w.doc.nodes[id]
	switch n.kind {
	case .Text:
		write_normalized_text(w, n.tag)
	case .Comment:
		return
	case .Document:
		emit_children(w, id)
	case .Element:
		emit_element(w, id)
	}
}

@(private = "file")
emit_element :: proc(w: ^MD_Writer, id: Node_ID) {
	tag := w.doc.nodes[id].tag
	switch tag {
	case "script", "style", "noscript", "svg", "head":
		return
	case "template":
		if is_open_shadow_template(w.doc, id) {
			emit_children(w, id)
		}
		return

	case "h1", "h2", "h3", "h4", "h5", "h6":
		level := int(tag[1] - '0')
		content := render_inline_children(w.doc, id, w.base_url, w.sanitize, in_heading = true)
		if len(content) == 0 {
			return
		}
		ensure_blank_line(w)
		for _ in 0 ..< level {
			strings.write_byte(&w.buf, '#')
		}
		strings.write_byte(&w.buf, ' ')
		strings.write_string(&w.buf, content)
		w.newline_count = 0
		ensure_blank_line(w)

	case "p":
		ensure_blank_line(w)
		emit_children(w, id)
		ensure_blank_line(w)

	case "br":
		if w.inline_only {
			w.pending_space = true
		} else {
			w.pending_space = false
			strings.write_byte(&w.buf, '\n')
			w.newline_count += 1
		}

	case "hr":
		ensure_blank_line(w)
		write_raw(w, "---")
		ensure_blank_line(w)

	case "strong", "b":
		emit_wrapped_inline(w, id, "**")

	case "em", "i":
		emit_wrapped_inline(w, id, "*")

	case "del", "s", "strike":
		emit_wrapped_inline(w, id, "~~")

	case "code", "kbd", "samp":
		emit_inline_code(w, id)

	case "pre":
		emit_pre(w, id)

	case "a":
		emit_link(w, id)

	case "img":
		emit_image(w, id)

	case "blockquote":
		emit_blockquote(w, id)

	case "figcaption":
		ensure_blank_line(w)
		emit_wrapped_inline(w, id, "*")
		ensure_blank_line(w)

	case "ul":
		emit_list(w, id, ordered = false)

	case "ol":
		emit_list(w, id, ordered = true)

	case "table":
		emit_table(w, id)
	case "tr":
		ensure_newline(w)
		emit_children(w, id)
		ensure_newline(w)

	case "dl":
		ensure_blank_line(w)
		emit_children(w, id)
		ensure_blank_line(w)

	case "dt":
		ensure_blank_line(w)
		emit_wrapped_inline(w, id, "**")
		ensure_newline(w)

	case "dd":
		ensure_newline(w)
		write_raw(w, ": ")
		emit_children(w, id)
		ensure_blank_line(w)

	case "div",
	     "section",
	     "article",
	     "main",
	     "header",
	     "footer",
	     "aside",
	     "nav",
	     "search",
	     "hgroup",
	     "dialog",
	     "figure",
	     "address",
	     "details",
	     "summary":
		ensure_blank_line(w)
		emit_children(w, id)
		ensure_blank_line(w)

	case:
		emit_children(w, id)
	}
}

@(private = "file")
render_inline_children :: proc(
	doc: ^Document,
	id: Node_ID,
	base_url: string,
	sanitize: bool,
	in_heading := false,
	in_table_cell := false,
) -> string {
	sub := MD_Writer {
		doc           = doc,
		buf           = strings.builder_make(0, 256, context.temp_allocator),
		base_url      = base_url,
		sanitize      = sanitize,
		inline_only   = true,
		in_table_cell = in_table_cell,
		in_heading    = in_heading,
		newline_count = 0,
	}
	emit_children(&sub, id)
	return strings.trim_space(strings.to_string(sub.buf))
}

@(private = "file")
emit_wrapped_inline :: proc(w: ^MD_Writer, id: Node_ID, marker: string) {
	inner := render_inline_children(w.doc, id, w.base_url, w.sanitize)
	if len(inner) == 0 {
		return
	}
	write_raw(w, marker)
	write_raw(w, inner)
	write_raw(w, marker)
}

@(private = "file")
emit_inline_code :: proc(w: ^MD_Writer, id: Node_ID) {
	raw := collect_raw_text(w.doc, id, w.sanitize, context.temp_allocator)
	trimmed := strings.trim(raw, "\r\n")
	if len(trimmed) == 0 {
		return
	}
	cleaned := trimmed
	if strings.index_byte(trimmed, '\n') >= 0 {
		cleaned, _ = strings.replace_all(trimmed, "\n", " ", context.temp_allocator)
	}
	max_run := max_backtick_run(cleaned)
	ticks := strings.repeat("`", max_run + 1, context.temp_allocator)
	needs_pad := cleaned[0] == '`' || cleaned[len(cleaned) - 1] == '`'
	write_raw(w, ticks)
	if needs_pad {
		write_raw(w, " ")
	}
	write_raw(w, cleaned)
	if needs_pad {
		write_raw(w, " ")
	}
	write_raw(w, ticks)
}

@(private = "file")
emit_pre :: proc(w: ^MD_Writer, id: Node_ID) {
	lang := detect_code_lang(w.doc, id)
	raw := collect_raw_text(w.doc, id, w.sanitize, context.temp_allocator)
	trimmed := strings.trim(raw, "\r\n")
	if len(trimmed) == 0 {
		return
	}
	if w.inline_only {
		emit_inline_code(w, id)
		return
	}
	max_run := max_backtick_run(trimmed)
	fence_len := max(3, max_run + 1)
	fence := strings.repeat("`", fence_len, context.temp_allocator)

	ensure_blank_line(w)
	strings.write_string(&w.buf, fence)
	if len(lang) > 0 {
		strings.write_string(&w.buf, lang)
	}
	strings.write_byte(&w.buf, '\n')
	strings.write_string(&w.buf, trimmed)
	strings.write_byte(&w.buf, '\n')
	strings.write_string(&w.buf, fence)
	w.newline_count = 0
	ensure_blank_line(w)
}

@(private = "file")
detect_code_lang :: proc(doc: ^Document, pre_id: Node_ID) -> string {
	child := doc.nodes[pre_id].first_child
	for child != NO_NODE {
		if doc.nodes[child].kind == .Element && doc.nodes[child].tag == "code" {
			if cls, ok := elem_attr(doc, child, "class"); ok {
				if lang := extract_lang_from_class(cls); len(lang) > 0 {
					return lang
				}
			}
			break
		}
		child = doc.nodes[child].next
	}
	if cls, ok := elem_attr(doc, pre_id, "class"); ok {
		return extract_lang_from_class(cls)
	}
	return ""
}

@(private = "file")
extract_lang_from_class :: proc(cls: string) -> string {
	it := cls
	for tok in strings.fields_iterator(&it) {
		if strings.has_prefix(tok, "language-") && len(tok) > len("language-") {
			return strings.trim_prefix(tok, "language-")
		}
		if strings.has_prefix(tok, "lang-") && len(tok) > len("lang-") {
			return strings.trim_prefix(tok, "lang-")
		}
	}
	return ""
}

@(private = "file")
emit_link :: proc(w: ^MD_Writer, id: Node_ID) {
	label := render_inline_children(w.doc, id, w.base_url, w.sanitize)
	href, has_href := elem_attr(w.doc, id, "href")
	href = strings.trim_space(href)

	if w.in_heading &&
	   has_href &&
	   strings.has_prefix(href, "#") &&
	   (label == "#" || label == "¶" || label == "§") {
		return
	}

	if !has_href || len(href) == 0 || has_prefix_fold(href, "javascript:") {
		if len(label) > 0 {
			write_raw(w, label)
		}
		return
	}

	resolved := resolve_url(w.base_url, href, context.temp_allocator)
	if len(label) == 0 {
		return
	}
	if cur := strings.to_string(w.buf);
	   len(cur) > 0 && cur[len(cur) - 1] == ')' && w.newline_count == 0 {
		w.pending_space = true
	}
	write_raw(w, "[")
	write_raw(w, label)
	write_raw(w, "](")
	write_raw(w, resolved)
	write_raw(w, ")")
}

@(private = "file")
emit_image :: proc(w: ^MD_Writer, id: Node_ID) {
	alt, _ := elem_attr(w.doc, id, "alt")
	alt = strings.trim_space(alt)
	if len(alt) == 0 {
		return
	}
	src := resolve_image_src(w.doc, id)
	if len(src) == 0 {
		return
	}
	resolved := resolve_url(w.base_url, src, context.temp_allocator)
	write_raw(w, "![")
	write_raw(w, alt)
	write_raw(w, "](")
	write_raw(w, resolved)
	write_raw(w, ")")
}

@(private = "file")
resolve_image_src :: proc(doc: ^Document, id: Node_ID) -> string {
	@(rodata, static)
	SRC_ATTRS := [?]string{"src", "data-src", "data-original", "data-lazy-src"}
	for name in SRC_ATTRS {
		if val, ok := elem_attr(doc, id, name); ok {
			if trimmed := strings.trim_space(val);
			   len(trimmed) > 0 && !has_prefix_fold(trimmed, "data:") {
				return trimmed
			}
		}
	}
	if url := first_srcset_attr(doc, id); len(url) > 0 {
		return url
	}
	if parent := doc.nodes[id].parent; parent != NO_NODE && doc.nodes[parent].tag == "picture" {
		child := doc.nodes[parent].first_child
		for child != NO_NODE {
			if doc.nodes[child].kind == .Element && doc.nodes[child].tag == "source" {
				if url := first_srcset_attr(doc, child); len(url) > 0 {
					return url
				}
			}
			child = doc.nodes[child].next
		}
	}
	return ""
}

@(private = "file")
first_srcset_attr :: proc(doc: ^Document, id: Node_ID) -> string {
	@(rodata, static)
	SRCSET_ATTRS := [?]string{"srcset", "data-srcset"}
	for name in SRCSET_ATTRS {
		if val, ok := elem_attr(doc, id, name); ok {
			if first := first_srcset_url(val); len(first) > 0 {
				return first
			}
		}
	}
	return ""
}

@(private = "file")
first_srcset_url :: proc(srcset: string) -> string {
	rest := srcset
	for part in strings.split_iterator(&rest, ",") {
		trimmed := strings.trim_space(part)
		if len(trimmed) == 0 {
			continue
		}
		url := trimmed
		if sp := strings.index_any(trimmed, " \t\n\r"); sp >= 0 {
			url = trimmed[:sp]
		}
		if len(url) > 0 && !has_prefix_fold(url, "data:") {
			return url
		}
	}
	return ""
}

@(private = "file")
emit_blockquote :: proc(w: ^MD_Writer, id: Node_ID) {
	sub := MD_Writer {
		doc           = w.doc,
		buf           = strings.builder_make(0, 512, context.temp_allocator),
		base_url      = w.base_url,
		sanitize      = w.sanitize,
		newline_count = 2,
	}
	emit_children(&sub, id)
	inner := strings.trim_space(strings.to_string(sub.buf))
	if len(inner) == 0 {
		return
	}
	ensure_blank_line(w)
	it := inner
	first := true
	for line in strings.split_lines_iterator(&it) {
		if !first {
			strings.write_byte(&w.buf, '\n')
		}
		first = false
		if len(line) == 0 {
			strings.write_byte(&w.buf, '>')
		} else {
			strings.write_string(&w.buf, "> ")
			strings.write_string(&w.buf, line)
		}
	}
	w.newline_count = 0
	ensure_blank_line(w)
}

@(private = "file")
emit_list :: proc(w: ^MD_Writer, id: Node_ID, ordered: bool) {
	if w.list_depth == 0 {
		ensure_blank_line(w)
	} else {
		ensure_newline(w)
	}
	w.list_depth += 1
	defer w.list_depth -= 1

	idx := 1
	child := w.doc.nodes[id].first_child
	for child != NO_NODE {
		if w.doc.nodes[child].kind == .Element && w.doc.nodes[child].tag == "li" {
			emit_list_item(w, child, ordered, idx)
			idx += 1
		}
		child = w.doc.nodes[child].next
	}

	if w.list_depth == 1 {
		ensure_blank_line(w)
	} else {
		ensure_newline(w)
	}
}

@(private = "file")
emit_list_item :: proc(w: ^MD_Writer, id: Node_ID, ordered: bool, idx: int) {
	sub := MD_Writer {
		doc           = w.doc,
		buf           = strings.builder_make(0, 256, context.temp_allocator),
		base_url      = w.base_url,
		sanitize      = w.sanitize,
		list_depth    = w.list_depth,
		newline_count = 2,
	}
	emit_children(&sub, id)
	inner := strings.trim_space(strings.to_string(sub.buf))
	if len(inner) == 0 {
		return
	}

	ensure_newline(w)
	indent_spaces := (w.list_depth - 1) * 4
	for _ in 0 ..< indent_spaces {
		strings.write_byte(&w.buf, ' ')
	}
	if ordered {
		fmt.sbprintf(&w.buf, "%d. ", idx)
	} else {
		strings.write_string(&w.buf, "- ")
	}

	it := inner
	first := true
	for line in strings.split_lines_iterator(&it) {
		if !first {
			strings.write_byte(&w.buf, '\n')
			if len(line) > 0 {
				for _ in 0 ..< indent_spaces + 4 {
					strings.write_byte(&w.buf, ' ')
				}
			}
		}
		first = false
		strings.write_string(&w.buf, line)
	}
	w.newline_count = 0
	ensure_newline(w)
}

@(private = "file")
has_nested_table :: proc(doc: ^Document, id: Node_ID) -> bool {
	child := doc.nodes[id].first_child
	for child != NO_NODE {
		n := &doc.nodes[child]
		if n.kind == .Element {
			if n.tag == "table" || has_nested_table(doc, child) {
				return true
			}
		}
		child = n.next
	}
	return false
}

@(private = "file")
emit_table :: proc(w: ^MD_Writer, table_id: Node_ID) {
	if has_nested_table(w.doc, table_id) {
		emit_children(w, table_id)
		return
	}

	rows := make([dynamic][dynamic]string, context.temp_allocator)
	collect_table_rows(w.doc, table_id, &rows, w.base_url, w.sanitize)
	if len(rows) == 0 {
		return
	}

	max_cols := 0
	for row in rows {
		if len(row) > max_cols {
			max_cols = len(row)
		}
	}
	if max_cols == 0 {
		return
	}

	ensure_blank_line(w)
	for row, r_idx in rows {
		strings.write_byte(&w.buf, '|')
		for c_idx in 0 ..< max_cols {
			cell := c_idx < len(row) ? row[c_idx] : ""
			if len(cell) > 0 {
				strings.write_byte(&w.buf, ' ')
				strings.write_string(&w.buf, cell)
				strings.write_string(&w.buf, " |")
			} else {
				strings.write_string(&w.buf, " |")
			}
		}
		strings.write_byte(&w.buf, '\n')

		if r_idx == 0 {
			strings.write_byte(&w.buf, '|')
			for _ in 0 ..< max_cols {
				strings.write_string(&w.buf, " --- |")
			}
			strings.write_byte(&w.buf, '\n')
		}
	}
	w.newline_count = 1
	ensure_blank_line(w)
}

@(private = "file")
collect_table_rows :: proc(
	doc: ^Document,
	id: Node_ID,
	rows: ^[dynamic][dynamic]string,
	base_url: string,
	sanitize: bool,
) {
	child := doc.nodes[id].first_child
	for child != NO_NODE {
		if doc.nodes[child].kind == .Element {
			switch doc.nodes[child].tag {
			case "thead", "tbody", "tfoot":
				collect_table_rows(doc, child, rows, base_url, sanitize)
			case "tr":
				cells := make([dynamic]string, context.temp_allocator)
				cell_id := doc.nodes[child].first_child
				for cell_id != NO_NODE {
					if doc.nodes[cell_id].kind == .Element {
						ctag := doc.nodes[cell_id].tag
						if ctag == "th" || ctag == "td" {
							append(
								&cells,
								render_inline_children(
									doc,
									cell_id,
									base_url,
									sanitize,
									in_table_cell = true,
								),
							)
						}
					}
					cell_id = doc.nodes[cell_id].next
				}
				if len(cells) > 0 {
					append(rows, cells)
				}
			}
		}
		child = doc.nodes[child].next
	}
}

collect_raw_text :: proc(
	doc: ^Document,
	id: Node_ID,
	sanitize: bool,
	allocator := context.allocator,
) -> string {
	b := strings.builder_make(0, 256, allocator)
	collect_raw_text_walk(doc, id, sanitize, &b)
	return strings.to_string(b)
}

@(private = "file")
collect_raw_text_walk :: proc(doc: ^Document, id: Node_ID, sanitize: bool, b: ^strings.Builder) {
	child := doc.nodes[id].first_child
	for child != NO_NODE {
		n := &doc.nodes[child]
		switch n.kind {
		case .Text:
			if sanitize {
				prev: rune
				for r in n.tag {
					if !should_strip_rune(r, prev) {
						strings.write_rune(b, r)
						prev = r
					}
				}
			} else {
				strings.write_string(b, n.tag)
			}
		case .Element:
			if n.tag == "br" {
				strings.write_byte(b, '\n')
			} else if n.tag != "script" &&
			   n.tag != "style" &&
			   !is_code_gutter_element(doc, child) {
				is_line := is_code_line_element(doc, child)
				collect_raw_text_walk(doc, child, sanitize, b)
				if is_line &&
				   n.next != NO_NODE &&
				   len(b.buf) > 0 &&
				   b.buf[len(b.buf) - 1] != '\n' {
					strings.write_byte(b, '\n')
				}
			}
		case .Comment, .Document:
		}
		child = n.next
	}
}

@(private = "file")
is_code_gutter_element :: proc(doc: ^Document, id: Node_ID) -> bool {
	if ah, ok := elem_attr(doc, id, "aria-hidden");
	   ok && strings.equal_fold(strings.trim_space(ah), "true") {
		return true
	}
	if style, ok := elem_attr(doc, id, "style"); ok && style_has_user_select_none(style) {
		return true
	}
	cls, ok := elem_attr(doc, id, "class")
	if !ok {
		return false
	}
	it := cls
	for tok in strings.fields_iterator(&it) {
		switch tok {
		case "ln",
		     "lnt",
		     "lineno",
		     "linenos",
		     "linenumber",
		     "line-number",
		     "line-numbers-rows",
		     "hljs-ln-numbers",
		     "react-syntax-highlighter-line-number",
		     "rouge-gutter",
		     "gutter":
			return true
		}
	}
	return false
}

@(private = "file")
style_has_user_select_none :: proc(style: string) -> bool {
	rest := style
	for decl in strings.split_iterator(&rest, ";") {
		prop, sep, val := strings.partition(decl, ":")
		if len(sep) == 0 {
			continue
		}
		prop = strings.trim_space(prop)
		if strings.equal_fold(prop, "user-select") ||
		   strings.equal_fold(prop, "-webkit-user-select") {
			if strings.equal_fold(strings.trim_space(val), "none") {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_code_line_element :: proc(doc: ^Document, id: Node_ID) -> bool {
	tag := doc.nodes[id].tag
	switch tag {
	case "div", "p", "li", "tr":
		return true
	case "span":
		cls, ok := elem_attr(doc, id, "class")
		if !ok {
			return false
		}
		it := cls
		for tok in strings.fields_iterator(&it) {
			switch tok {
			case "line", "code-line", "doc-code-line", "cl":
				return true
			}
		}
	}
	return false
}

@(private = "file")
max_backtick_run :: proc(s: string) -> int {
	best := 0
	cur := 0
	for i in 0 ..< len(s) {
		if s[i] == '`' {
			cur += 1
			if cur > best {
				best = cur
			}
		} else {
			cur = 0
		}
	}
	return best
}

resolve_url :: proc(base_url: string, href: string, allocator := context.allocator) -> string {
	if len(href) == 0 || len(base_url) == 0 {
		return strings.clone(href, allocator)
	}
	if strings.has_prefix(href, "http://") ||
	   strings.has_prefix(href, "https://") ||
	   strings.has_prefix(href, "mailto:") ||
	   strings.has_prefix(href, "#") {
		return strings.clone(href, allocator)
	}

	scheme, host, path, _, _ := net.split_url(base_url, context.temp_allocator)
	if len(scheme) == 0 || len(host) == 0 {
		return strings.clone(href, allocator)
	}
	if strings.has_prefix(href, "//") {
		return fmt.aprintf("%s:%s", scheme, href, allocator = allocator)
	}
	if href[0] == '?' {
		base_path := len(path) > 0 ? path : "/"
		return fmt.aprintf("%s://%s%s%s", scheme, host, base_path, href, allocator = allocator)
	}
	if href[0] == '/' {
		return fmt.aprintf(
			"%s://%s%s",
			scheme,
			host,
			normalize_url_path(href),
			allocator = allocator,
		)
	}

	dir := "/"
	if slash := strings.last_index_byte(path, '/'); slash >= 0 {
		dir = path[:slash + 1]
	}
	joined := fmt.tprintf("%s%s", dir, href)
	return fmt.aprintf(
		"%s://%s%s",
		scheme,
		host,
		normalize_url_path(joined),
		allocator = allocator,
	)
}

@(private = "file")
normalize_url_path :: proc(raw: string) -> string {
	if !strings.contains(raw, "/.") {
		return raw
	}
	// Split off query/fragment before normalizing path segments
	path_end := len(raw)
	if q := strings.index_any(raw, "?#"); q >= 0 {
		path_end = q
	}
	path := raw[:path_end]
	suffix := raw[path_end:]
	trailing_slash := len(path) > 1 && path[len(path) - 1] == '/'

	segs := make([dynamic]string, 0, 8, context.temp_allocator)
	it := path
	for seg in strings.split_iterator(&it, "/") {
		switch seg {
		case "", ".":
		case "..":
			if len(segs) > 0 {
				pop(&segs)
			}
		case:
			append(&segs, seg)
		}
	}

	b := strings.builder_make(0, len(raw), context.temp_allocator)
	for seg in segs {
		strings.write_byte(&b, '/')
		strings.write_string(&b, seg)
	}
	if len(segs) == 0 || trailing_slash {
		strings.write_byte(&b, '/')
	}
	strings.write_string(&b, suffix)
	return strings.to_string(b)
}
