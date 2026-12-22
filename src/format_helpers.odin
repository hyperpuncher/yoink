package yoink

import "core:fmt"
import "core:strings"

// Emit callouts (Obsidian [data-callout], GitHub .markdown-alert, aside.callout-*,
// Hugo .admonition, Bootstrap .alert.alert-*) as > [!type][+-] Title blocks.
emit_callout :: proc(w: ^MD_Writer, id: Node_ID) -> bool {
	doc := w.doc
	n := &doc.nodes[id]
	if n.attr_count == 0 {
		return false
	}

	raw_type := ""
	fold := ""
	cls := ""
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "data-callout":
			raw_type = strings.trim_space(a.value)
		case "data-callout-fold":
			fold = strings.trim_space(a.value)
		case "class":
			cls = a.value
		}
	}

	kind := ""
	title_class := ""
	content_class := ""

	if len(raw_type) > 0 && contains_fold(cls, "callout") {
		kind = raw_type
		if len(fold) == 0 {
			if has_whitespace_token(cls, "is-collapsed") {
				fold = "-"
			} else if has_whitespace_token(cls, "is-collapsible") {
				fold = "+"
			}
		}
		title_class = "callout-title"
		content_class = "callout-content"
	} else if has_whitespace_token(cls, "markdown-alert") {
		kind = "note"
		it := cls
		for tok in strings.fields_iterator(&it) {
			if strings.has_prefix(tok, "markdown-alert-") && len(tok) > len("markdown-alert-") {
				kind = tok[len("markdown-alert-"):]
				break
			}
		}
		title_class = "markdown-alert-title"
	} else if n.tag == "aside" && contains_fold(cls, "callout") {
		kind = "note"
		it := cls
		for tok in strings.fields_iterator(&it) {
			if strings.has_prefix(tok, "callout-") && len(tok) > len("callout-") {
				kind = tok[len("callout-"):]
				break
			}
		}
		content_class = "callout-content"
	} else if has_whitespace_token(cls, "admonition") {
		kind = "note"
		it := cls
		for tok in strings.fields_iterator(&it) {
			switch tok {
			case "info",
			     "warning",
			     "note",
			     "tip",
			     "danger",
			     "caution",
			     "important",
			     "abstract",
			     "success",
			     "question",
			     "failure",
			     "bug",
			     "example",
			     "quote":
				kind = tok
			}
		}
		title_class = "admonition-title"
		content_class = "admonition-content"
	} else if has_whitespace_token(cls, "alert") {
		it := cls
		for tok in strings.fields_iterator(&it) {
			if strings.has_prefix(tok, "alert-") &&
			   tok != "alert-dismissible" &&
			   len(tok) > len("alert-") {
				kind = tok[len("alert-"):]
				break
			}
		}
		if len(kind) == 0 {
			return false
		}
		title_class = "alert-heading"
	} else {
		return false
	}

	title := ""
	title_node := NO_NODE
	if len(title_class) > 0 {
		title_node = find_desc_class(doc, id, title_class)
		if title_node == NO_NODE && title_class == "alert-heading" {
			title_node = find_desc_class(doc, id, "alert-title")
		}
		if title_node != NO_NODE {
			title_inner := find_desc_class(doc, title_node, "callout-title-inner")
			src := title_inner != NO_NODE ? title_inner : title_node
			title = strings.trim_space(
				collect_raw_text(doc, src, w.sanitize, context.temp_allocator),
			)
		}
	}
	if len(title) == 0 && len(kind) > 0 {
		tb := strings.builder_make(0, len(kind), context.temp_allocator)
		c0 := kind[0]
		if c0 >= 'a' && c0 <= 'z' {
			strings.write_byte(&tb, c0 - ('a' - 'A'))
		} else {
			strings.write_byte(&tb, c0)
		}
		if len(kind) > 1 {
			strings.write_string(&tb, kind[1:])
		}
		title = strings.to_string(tb)
	}

	content_node := NO_NODE
	if len(content_class) > 0 {
		content_node = find_desc_class(doc, id, content_class)
		if content_node == NO_NODE && content_class == "admonition-content" {
			content_node = find_desc_class(doc, id, "details-content")
		}
	}

	sub := MD_Writer {
		doc           = doc,
		buf           = strings.builder_make(0, 256, context.temp_allocator),
		base_url      = w.base_url,
		sanitize      = w.sanitize,
		newline_count = 2,
	}
	if content_node != NO_NODE {
		emit_children(&sub, content_node)
	} else {
		child := n.first_child
		for child != NO_NODE {
			if child != title_node {
				emit_node(&sub, child)
			}
			child = doc.nodes[child].next
		}
	}
	body := strings.trim_space(strings.to_string(sub.buf))

	ensure_blank_line(w)
	strings.write_string(&w.buf, "> [!")
	strings.write_string(&w.buf, kind)
	strings.write_byte(&w.buf, ']')
	if fold == "-" || fold == "+" {
		strings.write_string(&w.buf, fold)
	}
	if len(title) > 0 {
		strings.write_byte(&w.buf, ' ')
		strings.write_string(&w.buf, title)
	}
	if len(body) > 0 {
		it := body
		for line in strings.split_lines_iterator(&it) {
			strings.write_byte(&w.buf, '\n')
			if len(line) > 0 {
				strings.write_string(&w.buf, "> ")
				strings.write_string(&w.buf, line)
			} else {
				strings.write_byte(&w.buf, '>')
			}
		}
	}
	w.newline_count = 0
	ensure_blank_line(w)
	return true
}

// Emit Hexo/Chroma/Rouge <figure class="highlight ..."> or <div class="highlight ...">
// containing a gutter+code table directly as a fenced code block.
emit_highlight_wrapper :: proc(w: ^MD_Writer, id: Node_ID) -> bool {
	doc := w.doc
	if !has_class_token(doc, id, "highlight") {
		return false
	}
	tbl := find_first_tag(doc, id, "table")
	if tbl == NO_NODE {
		return false
	}
	code_td := find_desc_class(doc, tbl, "code")
	if code_td == NO_NODE {
		code_td = find_desc_class(doc, tbl, "rouge-code")
	}
	code_pre := code_td != NO_NODE ? find_first_tag(doc, code_td, "pre") : NO_NODE
	if code_pre == NO_NODE {
		code_pre = find_non_gutter_pre(doc, tbl)
	}
	if code_pre == NO_NODE {
		return false
	}
	lang := detect_code_lang(doc, code_pre)
	if len(lang) == 0 {
		lang = detect_code_lang(doc, id)
	}
	raw := collect_raw_text(doc, code_pre, w.sanitize, context.temp_allocator)
	trimmed := strings.trim(raw, "\r\n")
	if len(trimmed) == 0 {
		return true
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
	return true
}

@(private = "file")
find_non_gutter_pre :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	child := doc.nodes[id].first_child
	for child != NO_NODE {
		n := &doc.nodes[child]
		if n.kind == .Element {
			if has_class_token(doc, child, "gutter") ||
			   has_class_token(doc, child, "rouge-gutter") {
				child = n.next
				continue
			}
			if n.tag == "pre" {
				if find_desc_class(doc, child, "lnt") == NO_NODE &&
				   find_desc_class(doc, child, "lineno") == NO_NODE {
					return child
				}
			} else if found := find_non_gutter_pre(doc, child); found != NO_NODE {
				return found
			}
		}
		child = n.next
	}
	return NO_NODE
}

// Special <span> handling: fnref spans, arXiv footnote marks/tags, KaTeX containers.
emit_span_special :: proc(w: ^MD_Writer, id: Node_ID) -> bool {
	doc := w.doc
	n := &doc.nodes[id]
	if n.attr_count == 0 {
		return false
	}
	cls := ""
	id_attr := ""
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "class":
			cls = a.value
		case "id":
			id_attr = a.value
		}
	}
	if has_prefix_fold(id_attr, "fnref:") {
		return emit_footnote_ref(w, id)
	}
	if len(cls) > 0 {
		if has_whitespace_token(cls, "katex") {
			if m := find_first_tag(doc, id, "math"); m != NO_NODE {
				emit_math_element(w, m)
				return true
			}
		}
		if has_whitespace_token(cls, "ltx_role_footnotemark") {
			if mark := find_desc_class(doc, id, "ltx_note_mark"); mark != NO_NODE {
				txt := strings.trim_space(
					collect_raw_text(doc, mark, w.sanitize, context.temp_allocator),
				)
				if len(txt) > 0 {
					write_raw(w, "<sup>")
					write_raw(w, txt)
					write_raw(w, "</sup>")
					return true
				}
			}
		}
		if has_whitespace_token(cls, "sidenote") {
			if doc_has_cached_class(doc, &w.has_fn_defs, "footnote-definitions") {
				return true
			}
			collect_footnote_node(w, id, strip_leading_sup = true, emit_ref = true)
			return true
		}
		if has_whitespace_token(cls, "inline-footnote") {
			if body_el := find_desc_class(doc, id, "footnoteContent"); body_el != NO_NODE {
				collect_footnote_node(w, body_el, strip_leading_sup = false, emit_ref = true)
				return true
			}
		}
		if has_whitespace_token(cls, "ltx_note_mark") || has_whitespace_token(cls, "ltx_tag") {
			if strings.builder_len(w.buf) > 0 && w.newline_count == 0 {
				w.pending_space = true
			}
			emit_children(w, id)
			if strings.builder_len(w.buf) > 0 && w.newline_count == 0 {
				w.pending_space = true
			}
			return true
		}
	}
	return false
}

collect_footnote_node :: proc(
	w: ^MD_Writer,
	id: Node_ID,
	strip_leading_sup: bool,
	emit_ref: bool,
) {
	doc := w.doc
	if strip_leading_sup {
		if fc := next_elem_child(doc, doc.nodes[id].first_child);
		   fc != NO_NODE && doc.nodes[fc].tag == "sup" {
			node_remove(doc, fc)
		}
	}
	sub := MD_Writer {
		doc           = doc,
		buf           = strings.builder_make(0, 128, context.temp_allocator),
		base_url      = w.base_url,
		sanitize      = w.sanitize,
		newline_count = 2,
	}
	emit_children(&sub, id)
	body := strings.trim_space(strings.to_string(sub.buf))
	if len(body) == 0 {
		return
	}
	append(&w.footnotes, body)
	if emit_ref {
		write_raw(w, fmt.tprintf("[^%d]", len(w.footnotes)))
	}
}

// Emit <div class="footnote-definition"><sup><a ...>N</a></sup><div class="footnote-body">...</div></div> as [^N]: ...
emit_footnote_def_div :: proc(w: ^MD_Writer, id: Node_ID) -> bool {
	doc := w.doc
	if !has_class_token(doc, id, "footnote-definition") {
		return false
	}
	sup := find_first_tag(doc, id, "sup")
	body_div := find_desc_class(doc, id, "footnote-body")
	if sup == NO_NODE || body_div == NO_NODE {
		return false
	}
	num := strings.trim_space(collect_raw_text(doc, sup, w.sanitize, context.temp_allocator))
	num = strings.trim(num, "[](). ")
	if len(num) == 0 {
		return false
	}
	sub := MD_Writer {
		doc           = doc,
		buf           = strings.builder_make(0, 128, context.temp_allocator),
		base_url      = w.base_url,
		sanitize      = w.sanitize,
		newline_count = 2,
	}
	emit_children(&sub, body_div)
	body := strings.trim_space(strings.to_string(sub.buf))
	if len(body) == 0 {
		return true
	}
	ensure_blank_line(w)
	strings.write_string(&w.buf, "[^")
	strings.write_string(&w.buf, num)
	strings.write_string(&w.buf, "]: ")
	strings.write_string(&w.buf, body)
	w.newline_count = 0
	ensure_blank_line(w)
	return true
}

// Emit arXiv <cite class="ltx_cite"> internal bibliography links (#bib.*) as [^n] footnotes.
emit_arxiv_cite :: proc(w: ^MD_Writer, id: Node_ID) -> bool {
	doc := w.doc
	if !has_class_token(doc, id, "ltx_cite") {
		return false
	}
	wrote := false
	emit_arxiv_cite_links(w, id, &wrote)
	return wrote
}

@(private = "file")
emit_arxiv_cite_links :: proc(w: ^MD_Writer, id: Node_ID, wrote: ^bool) {
	ch := w.doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &w.doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "a" {
				if href, ok := elem_attr(w.doc, ch, "href"); ok && contains_fold(href, "#bib.") {
					txt := strings.trim_space(
						collect_raw_text(w.doc, ch, w.sanitize, context.temp_allocator),
					)
					txt = strings.trim(txt, "[]() ")
					if len(txt) > 0 {
						if wrote^ {
							write_raw(w, " ")
						}
						write_raw(w, "[^")
						write_raw(w, txt)
						write_raw(w, "]")
						wrote^ = true
					}
					ch = n.next
					continue
				}
			}
			emit_arxiv_cite_links(w, ch, wrote)
		}
		ch = n.next
	}
}

// Emit arXiv <ul class="ltx_biblist"> items as [^n]: ... footnote definitions.
emit_arxiv_biblist :: proc(w: ^MD_Writer, ul_id: Node_ID) -> bool {
	doc := w.doc
	if !has_class_token(doc, ul_id, "ltx_biblist") {
		return false
	}
	idx := 1
	ch := doc.nodes[ul_id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element && doc.nodes[ch].tag == "li" {
			label := ""
			if tag_el := find_desc_class(doc, ch, "ltx_tag"); tag_el != NO_NODE {
				label = strings.trim(
					strings.trim_space(
						collect_raw_text(doc, tag_el, w.sanitize, context.temp_allocator),
					),
					"[](). ",
				)
				node_remove(doc, tag_el)
			}
			if len(label) == 0 {
				label = fmt.tprintf("%d", idx)
			}
			sub := MD_Writer {
				doc           = doc,
				buf           = strings.builder_make(0, 256, context.temp_allocator),
				base_url      = w.base_url,
				sanitize      = w.sanitize,
				newline_count = 2,
			}
			emit_children(&sub, ch)
			body := strings.trim_space(strings.to_string(sub.buf))
			if len(body) > 0 {
				ensure_blank_line(w)
				strings.write_string(&w.buf, "[^")
				strings.write_string(&w.buf, label)
				strings.write_string(&w.buf, "]: ")
				strings.write_string(&w.buf, body)
				w.newline_count = 0
				ensure_blank_line(w)
			}
			idx += 1
		}
		ch = doc.nodes[ch].next
	}
	return true
}

// Format footnote definition <ol> as Markdown footnote definitions ([^id]: ...).
emit_footnote_list :: proc(w: ^MD_Writer, ol_id: Node_ID) -> bool {
	doc := w.doc
	is_fn :=
		has_class_token(doc, ol_id, "references") ||
		has_class_token(doc, ol_id, "footnotes") ||
		has_class_token(doc, ol_id, "wp-block-footnotes")
	if !is_fn {
		if p := doc.nodes[ol_id].parent; p != NO_NODE {
			pn := &doc.nodes[p]
			if pn.attr_count > 0 {
				for a in doc.attrs[pn.attr_start:pn.attr_start + pn.attr_count] {
					switch a.name {
					case "id":
						if strings.equal_fold(strings.trim_space(a.value), "footnotes") {
							is_fn = true
						}
					case "class":
						if contains_fold(a.value, "footnotes") {
							is_fn = true
						}
					case "role":
						if strings.equal_fold(strings.trim_space(a.value), "doc-endnotes") {
							is_fn = true
						}
					}
				}
			}
		}
	}
	if !is_fn {
		if li := find_first_tag(doc, ol_id, "li"); li != NO_NODE {
			if li_id, ok := elem_attr(doc, li, "id");
			   ok &&
			   (has_prefix_fold(li_id, "fn:") ||
					   has_prefix_fold(li_id, "fn-") ||
					   has_prefix_fold(li_id, "cite_note-")) {
				is_fn = true
			}
		}
	}
	if !is_fn {
		return false
	}

	idx := 1
	child := doc.nodes[ol_id].first_child
	for child != NO_NODE {
		if doc.nodes[child].kind == .Element && doc.nodes[child].tag == "li" {
			fn_label := ""
			// Use sequential numeric label (matches defuddle's standardized [^1], [^2], ... numbering)
			fn_label = fmt.tprintf("%d", idx)

			sub := MD_Writer {
				doc           = doc,
				buf           = strings.builder_make(0, 256, context.temp_allocator),
				base_url      = w.base_url,
				sanitize      = w.sanitize,
				newline_count = 2,
			}
			emit_children(&sub, child)
			body := strings.trim_space(strings.to_string(sub.buf))
			body = strings.trim_left(body, " \t^↑")
			body = strings.trim_right(body, " \t↩︎↩↑^")
			body = strings.trim_space(body)
			if len(body) > 0 {
				ensure_blank_line(w)
				strings.write_string(&w.buf, "[^")
				strings.write_string(&w.buf, fn_label)
				strings.write_string(&w.buf, "]: ")
				strings.write_string(&w.buf, body)
				w.newline_count = 0
				ensure_blank_line(w)
			}
			idx += 1
		}
		child = doc.nodes[child].next
	}
	return true
}

// Detect two-child <div>/<span> where child 0 is an all-digits line number gutter.
two_child_gutter_code :: proc(doc: ^Document, id: Node_ID) -> (Node_ID, bool) {
	n := &doc.nodes[id]
	if n.tag != "div" && n.tag != "span" {
		return NO_NODE, false
	}
	c0 := NO_NODE
	c1 := NO_NODE
	count := 0
	ch := n.first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			count += 1
			if count == 1 {
				c0 = ch
			} else if count == 2 {
				c1 = ch
			} else {
				return NO_NODE, false
			}
		}
		ch = doc.nodes[ch].next
	}
	if count != 2 {
		return NO_NODE, false
	}
	txt := strings.trim_space(collect_raw_text(doc, c0, false, context.temp_allocator))
	if len(txt) == 0 || len(txt) > 6 {
		return NO_NODE, false
	}
	for i in 0 ..< len(txt) {
		if txt[i] < '0' || txt[i] > '9' {
			return NO_NODE, false
		}
	}
	return c1, true
}

// MathML <mover> accent recognition (MDN <mover> + Temml/LaTeX).
mathml_mover_accent :: proc(doc: ^Document, over_id: Node_ID) -> (string, bool) {
	if over_id == NO_NODE {
		return "", false
	}
	t := strings.trim_space(collect_raw_text(doc, over_id, false, context.temp_allocator))
	switch t {
	case "→", "\u20d7":
		return "\\vec", true
	case "~", "˜", "∼", "\u0303":
		return "\\tilde", true
	case "^", "ˆ", "\u0302":
		return "\\hat", true
	case "˙", ".", "\u0307":
		return "\\dot", true
	case "¨", "\u0308":
		return "\\ddot", true
	case "¯", "‾", "−", "-", "\u0304":
		return "\\overline", true
	case "⏞":
		return "\\overbrace", true
	}
	return "", false
}

mathml_munder_accent :: proc(doc: ^Document, under_id: Node_ID) -> (string, bool) {
	if under_id == NO_NODE {
		return "", false
	}
	t := strings.trim_space(collect_raw_text(doc, under_id, false, context.temp_allocator))
	switch t {
	case "_", "̲", "¯", "‾", "−", "-":
		return "\\underline", true
	case "⏟":
		return "\\underbrace", true
	}
	return "", false
}

// Extract LaTeX from image rendering services (WordPress latex.php, CodeCogs, Google Charts,
// generic query params latex/chl/tex/eq/math, bare ?...\cmd, or path segment with %5C).
extract_latex_from_img :: proc(
	doc: ^Document,
	id: Node_ID,
) -> (
	tex: string,
	is_block: bool,
	ok: bool,
) {
	n := &doc.nodes[id]
	if n.attr_count == 0 {
		return "", false, false
	}
	src := ""
	alt := ""
	cls := ""
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "src":
			src = strings.trim_space(a.value)
		case "alt":
			alt = strings.trim_space(a.value)
		case "class":
			cls = a.value
		}
	}

	is_block =
		contains_fold(cls, "display") || contains_fold(cls, "block") || is_sole_child_of_p(doc, id)

	if has_class_token(doc, id, "latex") {
		if len(alt) > 0 {
			return alt, is_block, true
		}
	}

	if len(src) > 0 {
		if decoded, found := extract_latex_from_url(src); found {
			return decoded, is_block, true
		}
	}

	if len(alt) > 0 && looks_like_latex(alt) {
		if contains_fold(src, "eq") ||
		   contains_fold(src, "math") ||
		   contains_fold(src, "latex") ||
		   contains_fold(src, "tex") ||
		   contains_fold(cls, "math") ||
		   contains_fold(cls, "equation") {
			return alt, is_block, true
		}
	}

	return "", false, false
}

@(private = "file")
is_sole_child_of_p :: proc(doc: ^Document, id: Node_ID) -> bool {
	p := doc.nodes[id].parent
	if p == NO_NODE || doc.nodes[p].tag != "p" {
		return false
	}
	ch := doc.nodes[p].first_child
	for ch != NO_NODE {
		if ch != id {
			cn := &doc.nodes[ch]
			if cn.kind == .Element {
				return false
			}
			if cn.kind == .Text && len(strings.trim_space(cn.tag)) > 0 {
				return false
			}
		}
		ch = doc.nodes[ch].next
	}
	return true
}

@(private = "file")
looks_like_latex :: proc(s: string) -> bool {
	for i := 0; i + 2 < len(s); i += 1 {
		if s[i] == '\\' {
			c1 := s[i + 1]
			c2 := s[i + 2]
			if ((c1 >= 'a' && c1 <= 'z') || (c1 >= 'A' && c1 <= 'Z')) &&
			   ((c2 >= 'a' && c2 <= 'z') || (c2 >= 'A' && c2 <= 'Z')) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
extract_latex_from_url :: proc(src: string) -> (string, bool) {
	if q := strings.index_byte(src, '?'); q >= 0 {
		query := src[q + 1:]
		if hash := strings.index_byte(query, '#'); hash >= 0 {
			query = query[:hash]
		}
		@(rodata, static)
		PARAMS := [?]string{"latex=", "chl=", "tex=", "eq=", "math="}
		rest := query
		for part in strings.split_iterator(&rest, "&") {
			for p in PARAMS {
				if has_prefix_fold(part, p) && len(part) > len(p) {
					val := percent_decode_latex(part[len(p):])
					if len(val) > 0 && (looks_like_latex(val) || has_prefix_fold(p, "latex=")) {
						return val, true
					}
				}
			}
		}
		if len(query) > 0 {
			val := percent_decode_latex(query)
			if looks_like_latex(val) {
				return val, true
			}
		}
	}
	path_part := src
	if q := strings.index_byte(path_part, '?'); q >= 0 {
		path_part = path_part[:q]
	}
	if contains_fold(path_part, "%5c") {
		last_slash := strings.last_index_byte(path_part, '/')
		seg := last_slash >= 0 ? path_part[last_slash + 1:] : path_part
		val := percent_decode_latex(seg)
		if looks_like_latex(val) {
			return val, true
		}
	}
	return "", false
}

@(private = "file")
percent_decode_latex :: proc(raw: string) -> string {
	b := strings.builder_make(0, len(raw), context.temp_allocator)
	i := 0
	for i < len(raw) {
		c := raw[i]
		if c == '+' {
			strings.write_byte(&b, ' ')
			i += 1
		} else if c == '%' && i + 2 < len(raw) {
			hi := hex_val(raw[i + 1])
			lo := hex_val(raw[i + 2])
			if hi >= 0 && lo >= 0 {
				strings.write_byte(&b, u8((hi << 4) | lo))
				i += 3
				continue
			}
			strings.write_byte(&b, c)
			i += 1
		} else {
			strings.write_byte(&b, c)
			i += 1
		}
	}
	return strings.trim_space(strings.to_string(b))
}

@(private = "file")
hex_val :: proc(c: u8) -> int {
	if c >= '0' && c <= '9' {
		return int(c - '0')
	}
	if c >= 'a' && c <= 'f' {
		return int(c - 'a') + 10
	}
	if c >= 'A' && c <= 'F' {
		return int(c - 'A') + 10
	}
	return -1
}

// MathJax v3 CHTML (<mjx-container> / <mjx-math>) direct LaTeX conversion.
emit_mjx_element :: proc(w: ^MD_Writer, id: Node_ID) {
	doc := w.doc
	if m := find_first_tag(doc, id, "math"); m != NO_NODE {
		emit_math_element(w, m)
		return
	}
	mjx_math := doc.nodes[id].tag == "mjx-math" ? id : find_first_tag(doc, id, "mjx-math")
	if mjx_math == NO_NODE {
		return
	}
	is_block := false
	if disp, ok := elem_attr(doc, id, "display");
	   ok && strings.equal_fold(strings.trim_space(disp), "true") {
		is_block = true
	} else if disp2, ok2 := elem_attr(doc, mjx_math, "display");
	   ok2 && strings.equal_fold(strings.trim_space(disp2), "true") {
		is_block = true
	}
	b := strings.builder_make(0, 64, context.temp_allocator)
	emit_mjx_node(doc, mjx_math, &b)
	tex := strings.trim_space(strings.to_string(b))
	if len(tex) > 0 {
		emit_latex(w, tex, is_block)
	}
}

@(private = "file")
emit_mjx_node :: proc(doc: ^Document, id: Node_ID, b: ^strings.Builder) {
	if id == NO_NODE {
		return
	}
	n := &doc.nodes[id]
	if n.kind == .Text {
		write_mjx_text(b, strings.trim_space(n.tag))
		return
	}
	if n.kind != .Element {
		return
	}
	switch n.tag {
	case "mjx-nstrut",
	     "mjx-dstrut",
	     "mjx-strut",
	     "mjx-line",
	     "mjx-spacer",
	     "mjx-break",
	     "mjx-mark":
		return
	case "mjx-mfrac":
		num := find_first_tag(doc, id, "mjx-num")
		den := find_first_tag(doc, id, "mjx-den")
		strings.write_string(b, "\\frac{")
		emit_mjx_children(doc, num, b)
		strings.write_string(b, "}{")
		emit_mjx_children(doc, den, b)
		strings.write_byte(b, '}')
		return
	case "mjx-msqrt":
		box := find_first_tag(doc, id, "mjx-box")
		strings.write_string(b, "\\sqrt{")
		emit_mjx_children(doc, box != NO_NODE ? box : id, b)
		strings.write_byte(b, '}')
		return
	case "mjx-msub", "mjx-msup":
		script := find_direct_child_tag(doc, id, "mjx-script")
		ch := n.first_child
		for ch != NO_NODE {
			if ch != script {
				emit_mjx_node(doc, ch, b)
			}
			ch = doc.nodes[ch].next
		}
		strings.write_string(b, n.tag == "mjx-msub" ? "_{" : "^{")
		emit_mjx_children(doc, script, b)
		strings.write_byte(b, '}')
		return
	case "mjx-msubsup":
		script := find_direct_child_tag(doc, id, "mjx-script")
		ch := n.first_child
		for ch != NO_NODE {
			if ch != script {
				emit_mjx_node(doc, ch, b)
			}
			ch = doc.nodes[ch].next
		}
		if script != NO_NODE {
			sup := NO_NODE
			sub := NO_NODE
			sc := doc.nodes[script].first_child
			for sc != NO_NODE {
				if doc.nodes[sc].kind == .Element && doc.nodes[sc].tag != "mjx-spacer" {
					if sup == NO_NODE {
						sup = sc
					}
					sub = sc
				}
				sc = doc.nodes[sc].next
			}
			if sub != NO_NODE && sub != sup {
				strings.write_string(b, "_{")
				emit_mjx_node(doc, sub, b)
				strings.write_string(b, "}^{")
				emit_mjx_node(doc, sup, b)
				strings.write_byte(b, '}')
			} else if sup != NO_NODE {
				strings.write_string(b, "_{")
				emit_mjx_node(doc, sup, b)
				strings.write_byte(b, '}')
			}
		}
		return
	case "mjx-munder", "mjx-mover", "mjx-munderover":
		base := find_first_tag(doc, id, "mjx-base")
		under := find_first_tag(doc, id, "mjx-under")
		over := find_first_tag(doc, id, "mjx-over")
		emit_mjx_children(doc, base, b)
		if under != NO_NODE {
			strings.write_string(b, "_{")
			emit_mjx_children(doc, under, b)
			strings.write_byte(b, '}')
		}
		if over != NO_NODE {
			strings.write_string(b, "^{")
			emit_mjx_children(doc, over, b)
			strings.write_byte(b, '}')
		}
		return
	case "mjx-mtext":
		strings.write_string(b, "\\text{")
		emit_mjx_children(doc, id, b)
		strings.write_byte(b, '}')
		return
	}
	emit_mjx_children(doc, id, b)
}

@(private = "file")
emit_mjx_children :: proc(doc: ^Document, id: Node_ID, b: ^strings.Builder) {
	if id == NO_NODE {
		return
	}
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		emit_mjx_node(doc, ch, b)
		ch = doc.nodes[ch].next
	}
}

@(private = "file")
find_direct_child_tag :: proc(doc: ^Document, id: Node_ID, tag: string) -> Node_ID {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element && doc.nodes[ch].tag == tag {
			return ch
		}
		ch = doc.nodes[ch].next
	}
	return NO_NODE
}

@(private = "file")
write_mjx_text :: proc(b: ^strings.Builder, s: string) {
	if len(s) == 0 {
		return
	}
	folded := strings.builder_make(0, len(s), context.temp_allocator)
	for r in s {
		if r >= 0x2061 && r <= 0x2064 {
			continue
		}
		strings.write_rune(&folded, fold_math_rune(r))
	}
	write_mathml_text(b, strings.to_string(folded))
}

@(private = "file")
fold_math_rune :: proc(r: rune) -> rune {
	if r >= 0x1D400 && r <= 0x1D6A3 {
		off := int(r - 0x1D400)
		idx := off % 52
		if idx < 26 {
			return rune('A' + idx)
		}
		return rune('a' + (idx - 26))
	}
	if r == 0x210E {
		return 'h'
	}
	if r >= 0x1D6FC && r <= 0x1D714 {
		return rune('α' + (r - 0x1D6FC))
	}
	if r >= 0x1D6C2 && r <= 0x1D6DA {
		return rune('α' + (r - 0x1D6C2))
	}
	if r >= 0x1D7CE && r <= 0x1D7FF {
		return rune('0' + ((r - 0x1D7CE) % 10))
	}
	return r
}

// Serialize content <svg> resolving CSS light-dark(), var(--...) (Tailwind + semantic fallbacks),
// and applying fallback fill/stroke on class-styled shapes whose external CSS was stripped.
serialize_svg_resolved :: proc(doc: ^Document, svg_id: Node_ID, b: ^strings.Builder) {
	needs_fallback := svg_needs_fallback_styles(doc, svg_id)
	serialize_svg_node(doc, svg_id, b, needs_fallback, false)
}

@(private = "file")
svg_needs_fallback_styles :: proc(doc: ^Document, svg_id: Node_ID) -> bool {
	if find_first_tag(doc, svg_id, "style") != NO_NODE {
		return false
	}
	return svg_has_unstyled_shape(doc, svg_id, false)
}

@(private = "file")
svg_has_unstyled_shape :: proc(doc: ^Document, id: Node_ID, in_non_rendered: bool) -> bool {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			non_r := in_non_rendered || is_svg_non_rendered(n.tag)
			if !non_r && is_svg_filled_tag(n.tag) {
				if _, has_cls := elem_attr(doc, ch, "class"); has_cls {
					if _, has_fill := elem_attr(doc, ch, "fill"); !has_fill {
						style, _ := elem_attr(doc, ch, "style")
						if !svg_style_has_prop(style, "fill") {
							return true
						}
					}
				}
			}
			if svg_has_unstyled_shape(doc, ch, non_r) {
				return true
			}
		}
		ch = n.next
	}
	return false
}

@(private = "file")
is_svg_non_rendered :: proc(tag: string) -> bool {
	switch tag {
	case "defs", "clippath", "mask", "pattern", "marker":
		return true
	}
	return false
}

@(private = "file")
is_svg_filled_tag :: proc(tag: string) -> bool {
	switch tag {
	case "path", "rect", "circle", "ellipse", "polygon":
		return true
	}
	return false
}

@(private = "file")
svg_style_has_prop :: proc(style: string, prop: string) -> bool {
	if len(style) == 0 {
		return false
	}
	rest := style
	for decl in strings.split_iterator(&rest, ";") {
		p, sep, _ := strings.partition(decl, ":")
		if len(sep) > 0 && strings.equal_fold(strings.trim_space(p), prop) {
			return true
		}
	}
	return false
}

@(private = "file")
serialize_svg_node :: proc(
	doc: ^Document,
	id: Node_ID,
	b: ^strings.Builder,
	needs_fallback: bool,
	in_non_rendered: bool,
) {
	n := &doc.nodes[id]
	switch n.kind {
	case .Text:
		write_escaped_html_text(b, n.tag)
	case .Element:
		non_r := in_non_rendered || is_svg_non_rendered(n.tag)
		strings.write_byte(b, '<')
		strings.write_string(b, n.tag)

		has_fill := false
		fill_is_none := false
		has_stroke := false
		has_stroke_opacity := false
		has_class := false
		style_val := ""
		d_val := ""
		if n.attr_count > 0 {
			for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
				if a.name == "class" {
					has_class = len(strings.trim_space(a.value)) > 0
					continue
				}
				val := a.value
				if a.name == "style" {
					val = resolve_svg_css_value(val)
					style_val = val
				} else if is_svg_color_attr(a.name) {
					val = resolve_svg_css_value(val)
				}
				if a.name == "fill" {
					has_fill = true
					fill_is_none = strings.equal_fold(strings.trim_space(val), "none")
				} else if a.name == "stroke" {
					has_stroke = true
				} else if a.name == "stroke-opacity" {
					has_stroke_opacity = true
				} else if a.name == "d" {
					d_val = val
				}
				attr_name := a.name
				switch attr_name {
				case "viewbox":
					attr_name = "viewBox"
				case "preserveaspectratio":
					attr_name = "preserveAspectRatio"
				}
				strings.write_byte(b, ' ')
				strings.write_string(b, attr_name)
				strings.write_string(b, "=\"")
				write_escaped_attr_val(b, val)
				strings.write_byte(b, '"')
			}
		}

		if needs_fallback && has_class && !non_r {
			is_text := n.tag == "text" || n.tag == "tspan"
			is_stroke := n.tag == "line" || n.tag == "polyline"
			is_filled := is_svg_filled_tag(n.tag)
			has_fill_any := has_fill || svg_style_has_prop(style_val, "fill")
			has_stroke_any := has_stroke || svg_style_has_prop(style_val, "stroke")
			if is_text && !has_fill_any {
				strings.write_string(b, " fill=\"currentColor\"")
			} else if is_filled && !has_fill_any {
				strings.write_string(b, " fill=\"none\"")
				fill_is_none = true
			}
			if !has_stroke_any {
				if is_stroke {
					strings.write_string(b, " stroke=\"currentColor\"")
					if !has_stroke_opacity {
						strings.write_string(b, " stroke-opacity=\"0.2\"")
					}
				} else if is_filled && (!has_fill_any || fill_is_none) {
					dt := strings.trim_space(d_val)
					closed := len(dt) > 0 && (dt[len(dt) - 1] == 'Z' || dt[len(dt) - 1] == 'z')
					if !closed {
						strings.write_string(b, " stroke=\"currentColor\"")
					}
				}
			}
		}

		strings.write_byte(b, '>')
		if !is_void_tag(n.tag) {
			ch := n.first_child
			for ch != NO_NODE {
				serialize_svg_node(doc, ch, b, needs_fallback, non_r)
				ch = doc.nodes[ch].next
			}
			strings.write_string(b, "</")
			strings.write_string(b, n.tag)
			strings.write_byte(b, '>')
		}
	case .Comment, .Document:
	}
}

@(private = "file")
is_svg_color_attr :: proc(name: string) -> bool {
	switch name {
	case "fill", "stroke", "color", "stop-color", "flood-color", "lighting-color":
		return true
	}
	return false
}

@(private = "file")
resolve_svg_css_value :: proc(raw: string) -> string {
	if !contains_fold(raw, "var(") && !contains_fold(raw, "light-dark(") {
		return raw
	}
	s := raw
	if contains_fold(s, "light-dark(") {
		b := strings.builder_make(0, len(s), context.temp_allocator)
		i := 0
		for i < len(s) {
			if i + 11 <= len(s) && strings.equal_fold(s[i:i + 11], "light-dark(") {
				start := i + 11
				depth := 1
				comma := -1
				j := start
				for j < len(s) && depth > 0 {
					if s[j] == '(' {
						depth += 1
					} else if s[j] == ')' {
						depth -= 1
					} else if s[j] == ',' && depth == 1 && comma < 0 {
						comma = j
					}
					j += 1
				}
				if comma > start {
					strings.write_string(&b, strings.trim_space(s[start:comma]))
					i = j
					continue
				}
			}
			strings.write_byte(&b, s[i])
			i += 1
		}
		s = strings.to_string(b)
	}
	if !contains_fold(s, "var(") {
		return s
	}
	b := strings.builder_make(0, len(s), context.temp_allocator)
	i := 0
	for i < len(s) {
		if i + 4 <= len(s) && strings.equal_fold(s[i:i + 4], "var(") {
			start := i + 4
			depth := 1
			j := start
			for j < len(s) && depth > 0 {
				if s[j] == '(' {
					depth += 1
				} else if s[j] == ')' {
					depth -= 1
				}
				j += 1
			}
			if depth == 0 {
				inner := strings.trim_space(s[start:j - 1])
				strings.write_string(&b, resolve_css_var_expr(inner))
				i = j
				continue
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}

@(private = "file")
resolve_css_var_expr :: proc(inner: string) -> string {
	name := inner
	fallback := ""
	if comma := strings.index_byte(inner, ','); comma >= 0 {
		name = strings.trim_space(inner[:comma])
		fallback = strings.trim_space(inner[comma + 1:])
	}
	if len(fallback) > 0 && !contains_fold(fallback, "var(") {
		return fallback
	}
	if strings.has_prefix(name, "--") {
		name = name[2:]
	}
	if hex, ok := lookup_tailwind_color_var(name); ok {
		return hex
	}
	if has_suffix_fold(name, "-black") || strings.equal_fold(name, "black") {
		return "#000"
	}
	if has_suffix_fold(name, "-white") || strings.equal_fold(name, "white") {
		return "#fff"
	}
	if contains_fold(name, "background") ||
	   contains_fold(name, "card") ||
	   contains_fold(name, "surface") ||
	   contains_fold(name, "bg") {
		return "Canvas"
	}
	if contains_fold(name, "border") ||
	   contains_fold(name, "divider") ||
	   contains_fold(name, "separator") {
		return "#ccc"
	}
	if contains_fold(name, "muted") ||
	   contains_fold(name, "subtle") ||
	   contains_fold(name, "secondary") ||
	   contains_fold(name, "placeholder") {
		return "#888"
	}
	return "currentColor"
}

@(private = "file")
has_suffix_fold :: proc(s: string, suffix: string) -> bool {
	return len(s) >= len(suffix) && strings.equal_fold(s[len(s) - len(suffix):], suffix)
}

@(private = "file")
TW_Color :: struct {
	color: string,
	shade: string,
	hex:   string,
}

@(private = "file")
lookup_tailwind_color_var :: proc(name: string) -> (string, bool) {
	last_dash := strings.last_index_byte(name, '-')
	if last_dash <= 0 || last_dash + 1 >= len(name) {
		return "", false
	}
	shade := name[last_dash + 1:]
	rest := name[:last_dash]
	prev_dash := strings.last_index_byte(rest, '-')
	color := prev_dash >= 0 ? rest[prev_dash + 1:] : rest
	if strings.equal_fold(color, "neutral") {
		color = "gray"
	} else if strings.equal_fold(color, "purple") {
		color = "violet"
	}
	@(rodata, static)
	PALETTE := [?]TW_Color {
		{"amber", "400", "#fbbf24"},
		{"amber", "500", "#f59e0b"},
		{"amber", "600", "#d97706"},
		{"amber", "700", "#b45309"},
		{"orange", "400", "#fb923c"},
		{"orange", "500", "#f97316"},
		{"orange", "600", "#ea580c"},
		{"yellow", "400", "#facc15"},
		{"yellow", "500", "#eab308"},
		{"yellow", "600", "#ca8a04"},
		{"slate", "300", "#cbd5e1"},
		{"slate", "400", "#94a3b8"},
		{"slate", "500", "#64748b"},
		{"slate", "600", "#475569"},
		{"slate", "700", "#334155"},
		{"zinc", "300", "#d4d4d8"},
		{"zinc", "400", "#a1a1aa"},
		{"zinc", "500", "#71717a"},
		{"zinc", "600", "#52525b"},
		{"gray", "300", "#d1d5db"},
		{"gray", "400", "#9ca3af"},
		{"gray", "500", "#6b7280"},
		{"gray", "600", "#4b5563"},
		{"green", "400", "#4ade80"},
		{"green", "500", "#22c55e"},
		{"green", "600", "#16a34a"},
		{"green", "700", "#15803d"},
		{"emerald", "500", "#10b981"},
		{"emerald", "600", "#059669"},
		{"teal", "500", "#14b8a6"},
		{"teal", "600", "#0d9488"},
		{"cyan", "500", "#06b6d4"},
		{"cyan", "600", "#0891b2"},
		{"blue", "400", "#60a5fa"},
		{"blue", "500", "#3b82f6"},
		{"blue", "600", "#2563eb"},
		{"blue", "700", "#1d4ed8"},
		{"indigo", "500", "#6366f1"},
		{"indigo", "600", "#4f46e5"},
		{"violet", "500", "#8b5cf6"},
		{"violet", "600", "#7c3aed"},
		{"red", "400", "#f87171"},
		{"red", "500", "#ef4444"},
		{"red", "600", "#dc2626"},
	}
	for entry in PALETTE {
		if entry.shade == shade && strings.equal_fold(entry.color, color) {
			return entry.hex, true
		}
	}
	return "", false
}
