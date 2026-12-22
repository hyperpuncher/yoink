package yoink

import "core:fmt"
import "core:net"
import "core:strings"

MD_Writer :: struct {
	doc:            ^Document,
	buf:            strings.Builder,
	footnotes:      [dynamic]string,
	base_url:       string,
	sanitize:       bool,
	inline_only:    bool,
	in_table_cell:  bool,
	in_heading:     bool,
	list_depth:     int,
	pending_space:  bool,
	newline_count:  int,
	has_p_footnote: i8,
	has_fn_defs:    i8,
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
		footnotes     = make([dynamic]string, context.temp_allocator),
		base_url      = base_url,
		sanitize      = sanitize,
		newline_count = 2,
	}
	emit_node(&w, id)
	for fn_body, idx in w.footnotes {
		ensure_blank_line(&w)
		fmt.sbprintf(&w.buf, "[^%d]: %s", idx + 1, fn_body)
		w.newline_count = 0
		ensure_blank_line(&w)
	}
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

emit_children :: proc(w: ^MD_Writer, id: Node_ID) {
	child := w.doc.nodes[id].first_child
	for child != NO_NODE {
		emit_node(w, child)
		child = w.doc.nodes[child].next
	}
}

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
	if emit_math_attr(w, id) {
		return
	}
	switch tag {
	case "math":
		emit_math_element(w, id)
		return
	case "script":
		if is_math_script(w.doc, id) {
			tex := strings.trim_space(
				collect_raw_text(w.doc, id, w.sanitize, context.temp_allocator),
			)
			if len(tex) > 0 {
				typ, _ := elem_attr(w.doc, id, "type")
				emit_latex(w, tex, contains_fold(typ, "display"))
			}
		}
		return
	case "style", "head", "wbr":
		return
	case "mjx-container", "mjx-math":
		emit_mjx_element(w, id)
		return
	case "svg":
		if is_content_svg(w.doc, id) {
			ensure_blank_line(w)
			serialize_svg_resolved(w.doc, id, &w.buf)
			w.newline_count = 0
			ensure_blank_line(w)
		}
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
		if has_class_token(w.doc, id, "footnote") {
			collect_footnote_node(w, id, strip_leading_sup = true, emit_ref = false)
			return
		}
		ensure_blank_line(w)
		emit_children(w, id)
		ensure_blank_line(w)

	case "label":
		if has_class_token(w.doc, id, "footref") {
			return
		}
		emit_children(w, id)

	case "br":
		if w.in_table_cell {
			w.pending_space = false
			strings.write_string(&w.buf, "<br>")
		} else if w.inline_only {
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

	case "sup":
		if emit_footnote_ref(w, id) {
			return
		}
		emit_children(w, id)

	case "span":
		if emit_span_special(w, id) {
			return
		}
		emit_children(w, id)

	case "cite":
		if emit_arxiv_cite(w, id) {
			return
		}
		emit_children(w, id)

	case "a":
		emit_link(w, id)

	case "img":
		emit_image(w, id)

	case "iframe":
		emit_iframe(w, id)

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

	case "div", "aside", "figure":
		if emit_callout(w, id) {
			return
		}
		if emit_highlight_wrapper(w, id) {
			return
		}
		if w.doc.nodes[id].tag == "figure" {
			dedup_figure_picture_imgs(w.doc, id)
		}
		if n_tag_div := w.doc.nodes[id].tag == "div"; n_tag_div && emit_footnote_def_div(w, id) {
			return
		}
		ensure_blank_line(w)
		emit_children(w, id)
		ensure_blank_line(w)

	case "section",
	     "article",
	     "main",
	     "header",
	     "footer",
	     "nav",
	     "search",
	     "hgroup",
	     "dialog",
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

detect_code_lang :: proc(doc: ^Document, pre_id: Node_ID) -> string {
	if lang := elem_code_lang(doc, pre_id); len(lang) > 0 {
		return lang
	}
	child := doc.nodes[pre_id].first_child
	for child != NO_NODE {
		if doc.nodes[child].kind == .Element && doc.nodes[child].tag == "code" {
			if lang := elem_code_lang(doc, child); len(lang) > 0 {
				return lang
			}
			break
		}
		child = doc.nodes[child].next
	}
	p := doc.nodes[pre_id].parent
	for depth := 0; p != NO_NODE && depth < 4; depth += 1 {
		if lang := elem_code_lang(doc, p); len(lang) > 0 {
			return lang
		}
		p = doc.nodes[p].parent
	}
	return ""
}

@(private = "file")
elem_code_lang :: proc(doc: ^Document, id: Node_ID) -> string {
	n := &doc.nodes[id]
	if n.attr_count == 0 {
		return ""
	}
	cls := ""
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "data-lang", "data-language", "language":
			if v := strings.trim_space(a.value); len(v) > 0 {
				return v
			}
		case "class":
			cls = a.value
		}
	}
	if len(cls) > 0 {
		return extract_lang_from_class(cls)
	}
	return ""
}

@(private = "file")
extract_lang_from_class :: proc(cls: string) -> string {
	is_highlight := false
	it := cls
	for tok in strings.fields_iterator(&it) {
		if strings.has_prefix(tok, "language-") && len(tok) > len("language-") {
			return strings.trim_prefix(tok, "language-")
		}
		if strings.has_prefix(tok, "lang-") && len(tok) > len("lang-") {
			return strings.trim_prefix(tok, "lang-")
		}
		if strings.has_prefix(tok, "highlight-source-") && len(tok) > len("highlight-source-") {
			return strings.trim_prefix(tok, "highlight-source-")
		}
		if tok == "highlight" {
			is_highlight = true
		}
	}
	if is_highlight {
		it2 := cls
		for tok in strings.fields_iterator(&it2) {
			if is_known_code_lang(tok) {
				return tok
			}
		}
	}
	return ""
}

@(private = "file")
is_known_code_lang :: proc(tok: string) -> bool {
	switch tok {
	case "sh",
	     "bash",
	     "shell",
	     "zsh",
	     "c",
	     "cpp",
	     "c++",
	     "cs",
	     "csharp",
	     "css",
	     "diff",
	     "dockerfile",
	     "elixir",
	     "go",
	     "golang",
	     "graphql",
	     "haskell",
	     "hs",
	     "html",
	     "java",
	     "javascript",
	     "js",
	     "json",
	     "jsx",
	     "kotlin",
	     "latex",
	     "lean",
	     "lua",
	     "makefile",
	     "markdown",
	     "md",
	     "nix",
	     "objc",
	     "ocaml",
	     "odin",
	     "perl",
	     "php",
	     "plaintext",
	     "powershell",
	     "py",
	     "python",
	     "rb",
	     "ruby",
	     "rust",
	     "rs",
	     "scala",
	     "scheme",
	     "sql",
	     "swift",
	     "tex",
	     "toml",
	     "ts",
	     "tsx",
	     "typescript",
	     "wasm",
	     "xml",
	     "yaml",
	     "yml",
	     "zig":
		return true
	}
	return false
}

@(private = "file")
emit_link :: proc(w: ^MD_Writer, id: Node_ID) {
	href, has_href := elem_attr(w.doc, id, "href")
	href = strings.trim_space(href)
	if has_href &&
	   (contains_fold(href, "#fnref") ||
			   contains_fold(href, "#cite_ref-") ||
			   contains_fold(href, "action=share") ||
			   has_class_token(w.doc, id, "footnote-backref")) {
		return
	}

	// Unwrap arXiv internal cross-references (a.ltx_ref href="#...") to plain text
	if has_href && strings.has_prefix(href, "#") && has_class_token(w.doc, id, "ltx_ref") {
		emit_children(w, id)
		return
	}

	label := render_inline_children(w.doc, id, w.base_url, w.sanitize)
	if label == "↩︎" || label == "↩" || label == "↑" {
		return
	}

	if w.in_heading {
		if label == "#" || label == "¶" || label == "§" || label == "🔗" || len(label) == 0 {
			return
		}
		if cls, cok := elem_attr(w.doc, id, "class");
		   cok &&
		   (contains_fold(cls, "permalink") ||
				   contains_fold(cls, "heading-anchor") ||
				   contains_fold(cls, "anchor-link") ||
				   contains_fold(cls, "header-anchor")) {
			return
		}
		if title, tok := elem_attr(w.doc, id, "title"); tok && contains_fold(title, "permalink") {
			return
		}
		write_raw(w, label)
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
	// Unwrap self-linked lightbox images: [![alt](url)](url) -> ![alt](url)
	if strings.has_prefix(label, "![") && strings.has_suffix(label, ")") {
		if lp := strings.index(label, "]("); lp > 0 && label[lp + 2:len(label) - 1] == resolved {
			write_raw(w, label)
			return
		}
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
emit_iframe :: proc(w: ^MD_Writer, id: Node_ID) {
	src, ok := elem_attr(w.doc, id, "src")
	src = strings.trim_space(src)
	if !ok ||
	   len(src) == 0 ||
	   has_prefix_fold(src, "javascript:") ||
	   has_prefix_fold(src, "about:") {
		return
	}
	low := strings.to_lower(src, context.temp_allocator)
	if strings.contains(low, "youtube.com/embed/") ||
	   strings.contains(low, "youtube-nocookie.com/embed/") {
		if idx := strings.index(low, "/embed/"); idx >= 0 {
			vid := src[idx + len("/embed/"):]
			if q := strings.index_any(vid, "?&#/"); q >= 0 {
				vid = vid[:q]
			}
			if len(vid) > 0 {
				ensure_blank_line(w)
				write_raw(w, "![](https://www.youtube.com/watch?v=")
				write_raw(w, vid)
				write_raw(w, ")")
				ensure_blank_line(w)
				return
			}
		}
	}
	if strings.contains(low, "twitter.com/embed/tweet") {
		if idx := strings.index(low, "id="); idx >= 0 {
			tid := src[idx + 3:]
			if amp := strings.index_any(tid, "&#"); amp >= 0 {
				tid = tid[:amp]
			}
			if len(tid) > 0 {
				ensure_blank_line(w)
				write_raw(w, "![](https://x.com/i/status/")
				write_raw(w, tid)
				write_raw(w, ")")
				ensure_blank_line(w)
				return
			}
		}
	}
	if strings.contains(low, "x.com/") {
		ensure_blank_line(w)
		write_raw(w, "![](")
		write_raw(w, src)
		write_raw(w, ")")
		ensure_blank_line(w)
		return
	}
	if strings.contains(low, "player.vimeo.com/video/") {
		ensure_blank_line(w)
		serialize_html(w.doc, id, &w.buf)
		w.newline_count = 0
		ensure_blank_line(w)
	}
}

emit_footnote_ref :: proc(w: ^MD_Writer, sup_id: Node_ID) -> bool {
	a := find_first_tag(w.doc, sup_id, "a")
	if a != NO_NODE {
		href, has_href := elem_attr(w.doc, a, "href")
		if has_href && strings.index_byte(href, '#') >= 0 {
			txt := strings.trim_space(
				collect_raw_text(w.doc, a, w.sanitize, context.temp_allocator),
			)
			txt = strings.trim(txt, "[]()")
			if is_ascii_digits(txt) && len(txt) <= 4 {
				write_raw(w, "[^")
				write_raw(w, txt)
				write_raw(w, "]")
				return true
			}
			if hash := strings.index_byte(href, '#'); hash >= 0 {
				frag := href[hash + 1:]
				if has_prefix_fold(frag, "fn:") && len(frag) > 3 {
					write_raw(w, "[^")
					write_raw(w, frag[3:])
					write_raw(w, "]")
					return true
				}
			}
		}
	}
	if fn_id, ok := elem_attr(w.doc, sup_id, "id"); ok && has_prefix_fold(fn_id, "fnref:") {
		ref := strings.trim_space(fn_id[6:])
		if len(ref) > 0 {
			write_raw(w, "[^")
			write_raw(w, ref)
			write_raw(w, "]")
			return true
		}
	}
	// Bare numeric <sup>N</sup> referencing <p class="footnote">
	txt := strings.trim_space(collect_raw_text(w.doc, sup_id, w.sanitize, context.temp_allocator))
	if len(txt) <= 3 &&
	   is_ascii_digits(txt) &&
	   doc_has_cached_class(w.doc, &w.has_p_footnote, "footnote") {
		write_raw(w, "[^")
		write_raw(w, txt)
		write_raw(w, "]")
		return true
	}
	return false
}

is_ascii_digits :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

@(private = "file")
emit_image :: proc(w: ^MD_Writer, id: Node_ID) {
	if cls, cok := elem_attr(w.doc, id, "class");
	   cok && contains_fold(cls, "mwe-math-fallback-image") {
		return
	}
	if tex, is_block, ok := extract_latex_from_img(w.doc, id); ok {
		emit_latex(w, tex, is_block)
		return
	}
	alt, _ := elem_attr(w.doc, id, "alt")
	alt = strings.trim_space(alt)
	if is_small_or_avatar_img(w.doc, id, alt) {
		return
	}
	src := resolve_image_src(w.doc, id)
	if len(src) == 0 || is_hard_placeholder_img_src(src) {
		return
	}
	if contains_fold(src, "profile_images/") ||
	   contains_fold(src, "_normal.") ||
	   contains_fold(src, "fit=96,96") {
		return
	}
	if len(alt) == 0 && contains_fold(src, "avatar") {
		return
	}
	resolved := resolve_url(w.base_url, src, context.temp_allocator)
	if is_lightbox_duplicate_img(w.doc, id, resolved, w.base_url) {
		return
	}
	write_raw(w, "![")
	write_raw(w, alt)
	write_raw(w, "](")
	write_raw(w, resolved)
	write_raw(w, ")")
}

doc_has_cached_class :: #force_inline proc(doc: ^Document, cache: ^i8, cls: string) -> bool {
	if cache^ == 0 {
		cache^ = find_desc_class(doc, doc_root(doc), cls) != NO_NODE ? 2 : 1
	}
	return cache^ == 2
}

@(private = "file")
is_lightbox_duplicate_img :: proc(
	doc: ^Document,
	id: Node_ID,
	resolved: string,
	base_url: string,
) -> bool {
	prev_el := prev_element_sibling(doc, id)
	if prev_el == NO_NODE ||
	   doc.nodes[prev_el].tag != "a" ||
	   find_first_tag(doc, prev_el, "img") == NO_NODE {
		return false
	}
	href, ok := elem_attr(doc, prev_el, "href")
	return(
		ok &&
		resolve_url(base_url, strings.trim_space(href), context.temp_allocator) == resolved \
	)
}

@(private = "file")
dedup_figure_picture_imgs :: proc(doc: ^Document, fig_id: Node_ID) {
	if find_first_tag(doc, fig_id, "p") != NO_NODE {
		return
	}
	pic := find_first_tag(doc, fig_id, "picture")
	if pic == NO_NODE {
		return
	}
	pic_img := find_first_tag(doc, pic, "img")
	if pic_img == NO_NODE || len(resolve_image_src(doc, pic_img)) == 0 {
		return
	}
	remove_non_picture_imgs(doc, fig_id, pic)
}

@(private = "file")
remove_non_picture_imgs :: proc(doc: ^Document, id: Node_ID, keep_pic: Node_ID) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		next := doc.nodes[ch].next
		if ch != keep_pic && doc.nodes[ch].kind == .Element {
			if doc.nodes[ch].tag == "img" {
				node_remove(doc, ch)
			} else if doc.nodes[ch].tag != "figcaption" && doc.nodes[ch].tag != "picture" {
				remove_non_picture_imgs(doc, ch, keep_pic)
			}
		}
		ch = next
	}
}

@(private = "file")
is_small_or_avatar_img :: proc(doc: ^Document, id: Node_ID, alt: string) -> bool {
	if contains_fold(alt, "avatar") {
		return true
	}
	n := &doc.nodes[id]
	if n.attr_count == 0 {
		return false
	}
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "class":
			if contains_fold(a.value, "avatar") || contains_fold(a.value, "emoji") {
				return true
			}
		case "width", "height":
			if d := parse_px_int(a.value); d > 0 && d < 33 {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_hard_placeholder_img_src :: proc(src: string) -> bool {
	if len(src) == 0 ||
	   has_prefix_fold(src, "data:") ||
	   has_prefix_fold(src, "javascript:") ||
	   has_prefix_fold(src, "vbscript:") ||
	   has_prefix_fold(src, "about:") ||
	   has_prefix_fold(src, "blob:") {
		return true
	}
	return(
		contains_fold(src, "spacer.") ||
		contains_fold(src, "pixel.") ||
		contains_fold(src, "1x1") ||
		contains_fold(src, "transparent.") ||
		contains_fold(src, "grey.gif") \
	)
}

@(private = "file")
is_placeholder_img_src :: proc(src: string) -> bool {
	return(
		is_hard_placeholder_img_src(src) ||
		contains_fold(src, "blank.") ||
		contains_fold(src, "placeholder.") \
	)
}

resolve_image_src :: proc(doc: ^Document, id: Node_ID) -> string {
	if url, has_width := best_srcset_attr(doc, id); has_width && len(url) > 0 {
		return url
	}
	@(rodata, static)
	LAZY_ATTRS := [?]string {
		"data-src",
		"data-lazy-src",
		"data-original",
		"data-actualsrc",
		"data-image-loader",
		"data-lazy",
		"data-hi-res-src",
	}
	for name in LAZY_ATTRS {
		if val, ok := elem_attr(doc, id, name); ok {
			if trimmed := strings.trim_space(val); !is_placeholder_img_src(trimmed) {
				return trimmed
			}
		}
	}
	if val, ok := elem_attr(doc, id, "src"); ok {
		if trimmed := strings.trim_space(val); !is_hard_placeholder_img_src(trimmed) {
			return trimmed
		}
	}
	if url, _ := best_srcset_attr(doc, id); len(url) > 0 {
		return url
	}
	if parent := doc.nodes[id].parent; parent != NO_NODE && doc.nodes[parent].tag == "picture" {
		child := doc.nodes[parent].first_child
		for child != NO_NODE {
			if doc.nodes[child].kind == .Element && doc.nodes[child].tag == "source" {
				if url, _ := best_srcset_attr(doc, child); len(url) > 0 {
					return url
				}
			}
			child = doc.nodes[child].next
		}
	}
	return ""
}

@(private = "file")
best_srcset_attr :: proc(doc: ^Document, id: Node_ID) -> (url: string, has_width: bool) {
	@(rodata, static)
	SRCSET_ATTRS := [?]string{"data-srcset", "data-lazy-srcset", "srcset"}
	for name in SRCSET_ATTRS {
		if val, ok := elem_attr(doc, id, name); ok {
			if u, hw := best_srcset_url(val); len(u) > 0 {
				return u, hw
			}
		}
	}
	return "", false
}

// Tokenize srcset by whitespace (safe for CDN URLs containing commas like Substack/Cloudinary).
// Picks widest Nw descriptor; falls back to first non-placeholder URL.
@(private = "file")
best_srcset_url :: proc(srcset: string) -> (best_url: string, has_width: bool) {
	first_url := ""
	best_w := 0
	cur_url := ""
	it := srcset
	for tok in strings.fields_iterator(&it) {
		t := strings.trim_right(tok, ",")
		if len(t) == 0 {
			continue
		}
		if len(t) >= 2 && (t[len(t) - 1] == 'w' || t[len(t) - 1] == 'W') {
			w := 0
			all_digits := true
			for i in 0 ..< len(t) - 1 {
				if t[i] >= '0' && t[i] <= '9' {
					w = w * 10 + int(t[i] - '0')
				} else {
					all_digits = false
					break
				}
			}
			if all_digits && w > 0 {
				if len(cur_url) > 0 && !is_placeholder_img_src(cur_url) && w > best_w {
					best_w = w
					best_url = cur_url
					has_width = true
				}
				cur_url = ""
				continue
			}
		}
		if len(t) >= 2 &&
		   (t[len(t) - 1] == 'x' || t[len(t) - 1] == 'X') &&
		   t[0] >= '0' &&
		   t[0] <= '9' {
			cur_url = ""
			continue
		}
		u := strings.trim_left(t, ",")
		if len(u) > 0 {
			cur_url = u
			if len(first_url) == 0 && !is_placeholder_img_src(u) {
				first_url = u
			}
		}
	}
	if has_width {
		return best_url, true
	}
	return first_url, false
}

@(private = "file")
emit_math_attr :: proc(w: ^MD_Writer, id: Node_ID) -> bool {
	n := &w.doc.nodes[id]
	if n.attr_count == 0 {
		return false
	}
	tex := ""
	cls := ""
	for a in w.doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "data-math", "data-latex":
			if len(tex) == 0 {
				tex = a.value
			}
		case "class":
			cls = a.value
		}
	}
	tex = strings.trim_space(tex)
	if len(tex) == 0 {
		return false
	}
	is_block := n.tag == "div" || contains_fold(cls, "block") || contains_fold(cls, "display")
	emit_latex(w, tex, is_block)
	return true
}

emit_math_element :: proc(w: ^MD_Writer, id: Node_ID) {
	is_block := false
	if disp, ok := elem_attr(w.doc, id, "display");
	   ok && strings.equal_fold(strings.trim_space(disp), "block") {
		is_block = true
	}
	if tex, ok := elem_attr(w.doc, id, "alttext"); ok {
		if trimmed := strings.trim_space(tex); len(trimmed) > 0 {
			emit_latex(w, trimmed, is_block)
			return
		}
	}
	if ann := find_tex_annotation(w.doc, id); ann != NO_NODE {
		tex := strings.trim_space(collect_raw_text(w.doc, ann, w.sanitize, context.temp_allocator))
		if len(tex) > 0 {
			emit_latex(w, tex, is_block)
			return
		}
	}
	b := strings.builder_make(0, 64, context.temp_allocator)
	emit_mathml_tex(w.doc, id, &b)
	tex := strings.trim_space(strings.to_string(b))
	if len(tex) > 0 {
		emit_latex(w, tex, is_block)
	}
}

emit_latex :: proc(w: ^MD_Writer, tex: string, is_block: bool) {
	if is_block {
		ensure_blank_line(w)
		write_raw(w, "$$\n")
		write_raw(w, tex)
		write_raw(w, "\n$$")
		ensure_blank_line(w)
	} else {
		write_raw(w, "$")
		write_raw(w, tex)
		write_raw(w, "$")
	}
}

@(private = "file")
find_tex_annotation :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	if id == NO_NODE {
		return NO_NODE
	}
	n := &doc.nodes[id]
	if n.kind == .Element && n.tag == "annotation" {
		if enc, ok := elem_attr(doc, id, "encoding"); ok {
			if strings.equal_fold(strings.trim_space(enc), "application/x-tex") ||
			   strings.equal_fold(strings.trim_space(enc), "tex") ||
			   strings.equal_fold(strings.trim_space(enc), "latex") {
				return id
			}
		}
	}
	child := n.first_child
	for child != NO_NODE {
		if found := find_tex_annotation(doc, child); found != NO_NODE {
			return found
		}
		child = doc.nodes[child].next
	}
	return NO_NODE
}

@(private = "file")
emit_mathml_tex :: proc(doc: ^Document, id: Node_ID, b: ^strings.Builder) {
	if id == NO_NODE {
		return
	}
	n := &doc.nodes[id]
	if n.kind == .Text {
		t := strings.trim_space(n.tag)
		if len(t) > 0 {
			write_mathml_text(b, t)
		}
		return
	}
	if n.kind != .Element {
		return
	}
	switch n.tag {
	case "annotation", "annotation-xml":
		return
	case "mfrac":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		strings.write_string(b, "\\frac{")
		emit_mathml_tex(doc, c1, b)
		strings.write_string(b, "}{")
		emit_mathml_tex(doc, c2, b)
		strings.write_byte(b, '}')
		return
	case "msqrt":
		strings.write_string(b, "\\sqrt{")
		emit_mathml_children(doc, id, b)
		strings.write_byte(b, '}')
		return
	case "mroot":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		strings.write_string(b, "\\sqrt[")
		emit_mathml_tex(doc, c2, b)
		strings.write_string(b, "]{")
		emit_mathml_tex(doc, c1, b)
		strings.write_byte(b, '}')
		return
	case "msup":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		emit_mathml_tex(doc, c1, b)
		strings.write_string(b, "^{")
		emit_mathml_tex(doc, c2, b)
		strings.write_byte(b, '}')
		return
	case "msub":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		emit_mathml_tex(doc, c1, b)
		strings.write_string(b, "_{")
		emit_mathml_tex(doc, c2, b)
		strings.write_byte(b, '}')
		return
	case "msubsup":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		c3 := c2 != NO_NODE ? next_elem_child(doc, doc.nodes[c2].next) : NO_NODE
		emit_mathml_tex(doc, c1, b)
		strings.write_string(b, "_{")
		emit_mathml_tex(doc, c2, b)
		strings.write_string(b, "}^{")
		emit_mathml_tex(doc, c3, b)
		strings.write_byte(b, '}')
		return
	case "mover":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		if cmd, ok := mathml_mover_accent(doc, c2); ok {
			strings.write_string(b, cmd)
			strings.write_byte(b, '{')
			emit_mathml_tex(doc, c1, b)
			strings.write_byte(b, '}')
			return
		}
		strings.write_string(b, "\\overset{")
		emit_mathml_tex(doc, c2, b)
		strings.write_string(b, "}{")
		emit_mathml_tex(doc, c1, b)
		strings.write_byte(b, '}')
		return
	case "munder":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		if cmd, ok := mathml_munder_accent(doc, c2); ok {
			strings.write_string(b, cmd)
			strings.write_byte(b, '{')
			emit_mathml_tex(doc, c1, b)
			strings.write_byte(b, '}')
			return
		}
		strings.write_string(b, "\\underset{")
		emit_mathml_tex(doc, c2, b)
		strings.write_string(b, "}{")
		emit_mathml_tex(doc, c1, b)
		strings.write_byte(b, '}')
		return
	case "munderover":
		c1 := next_elem_child(doc, n.first_child)
		c2 := c1 != NO_NODE ? next_elem_child(doc, doc.nodes[c1].next) : NO_NODE
		c3 := c2 != NO_NODE ? next_elem_child(doc, doc.nodes[c2].next) : NO_NODE
		emit_mathml_tex(doc, c1, b)
		strings.write_string(b, "_{")
		emit_mathml_tex(doc, c2, b)
		strings.write_string(b, "}^{")
		emit_mathml_tex(doc, c3, b)
		strings.write_byte(b, '}')
		return
	case "menclose":
		notat, _ := elem_attr(doc, id, "notation")
		notat = strings.trim_space(notat)
		if strings.equal_fold(notat, "top") || has_class_token(doc, id, "tml-overline") {
			strings.write_string(b, "\\overline{")
			emit_mathml_children(doc, id, b)
			strings.write_byte(b, '}')
			return
		}
		if strings.equal_fold(notat, "bottom") {
			strings.write_string(b, "\\underline{")
			emit_mathml_children(doc, id, b)
			strings.write_byte(b, '}')
			return
		}
		if strings.equal_fold(notat, "box") {
			strings.write_string(b, "\\boxed{")
			emit_mathml_children(doc, id, b)
			strings.write_byte(b, '}')
			return
		}
		if equal_any_fold(notat, "updiagonalstrike", "horizontalstrike") {
			strings.write_string(b, "\\cancel{")
			emit_mathml_children(doc, id, b)
			strings.write_byte(b, '}')
			return
		}
		emit_mathml_children(doc, id, b)
		return
	case "mtable":
		// Flatten single-row <mlabeledtr> tagged equations (first <mtd> is label, rest is equation)
		if lrow := next_elem_child(doc, n.first_child);
		   lrow != NO_NODE &&
		   doc.nodes[lrow].tag == "mlabeledtr" &&
		   next_elem_child(doc, doc.nodes[lrow].next) == NO_NODE {
			label_td := next_elem_child(doc, doc.nodes[lrow].first_child)
			eq_td := label_td != NO_NODE ? next_elem_child(doc, doc.nodes[label_td].next) : NO_NODE
			for cur := eq_td; cur != NO_NODE; cur = next_elem_child(doc, doc.nodes[cur].next) {
				if doc.nodes[cur].tag == "mtd" {
					emit_mathml_children(doc, cur, b)
				}
			}
			if label_td != NO_NODE {
				strings.write_string(b, " \\quad ")
				emit_mathml_children(doc, label_td, b)
			}
			return
		}
		strings.write_string(b, "\\begin{aligned}")
		row := n.first_child
		first_row := true
		for row != NO_NODE {
			if doc.nodes[row].kind == .Element &&
			   (doc.nodes[row].tag == "mtr" || doc.nodes[row].tag == "mlabeledtr") {
				if !first_row {
					strings.write_string(b, " \\\\ ")
				}
				first_row = false
				cell := doc.nodes[row].first_child
				first_cell := true
				for cell != NO_NODE {
					if doc.nodes[cell].kind == .Element && doc.nodes[cell].tag == "mtd" {
						if !first_cell {
							strings.write_string(b, " & ")
						}
						first_cell = false
						emit_mathml_children(doc, cell, b)
					}
					cell = doc.nodes[cell].next
				}
			}
			row = doc.nodes[row].next
		}
		strings.write_string(b, "\\end{aligned}")
		return
	case "mi", "mn", "mo":
		if len(b.buf) > 0 {
			last := b.buf[len(b.buf) - 1]
			if (last >= 'a' && last <= 'z') ||
			   (last >= 'A' && last <= 'Z') ||
			   (last >= '0' && last <= '9') {
				strings.write_byte(b, ' ')
			}
		}
		if mv, ok := elem_attr(doc, id, "mathvariant");
		   ok && strings.equal_fold(strings.trim_space(mv), "bold") {
			strings.write_string(b, "\\mathbf{")
			emit_mathml_children(doc, id, b)
			strings.write_byte(b, '}')
			return
		}
		emit_mathml_children(doc, id, b)
		return
	case "mtext":
		strings.write_string(b, "\\text{")
		emit_mathml_children(doc, id, b)
		strings.write_byte(b, '}')
		return
	}
	emit_mathml_children(doc, id, b)
}

write_mathml_text :: proc(b: ^strings.Builder, s: string) {
	for r in s {
		switch r {
		case '±':
			strings.write_string(b, "\\pm ")
		case '≠':
			strings.write_string(b, "\\neq ")
		case '−':
			strings.write_byte(b, '-')
		case '≤':
			strings.write_string(b, "\\leq ")
		case '≥':
			strings.write_string(b, "\\geq ")
		case '·', '⋅':
			strings.write_string(b, "\\cdot ")
		case '×':
			strings.write_string(b, "\\times ")
		case '∂':
			strings.write_string(b, "\\partial ")
		case '∇':
			strings.write_string(b, "\\nabla ")
		case '∞':
			strings.write_string(b, "\\infty ")
		case '→':
			strings.write_string(b, "\\to ")
		case '⇒':
			strings.write_string(b, "\\Rightarrow ")
		case '≈':
			strings.write_string(b, "\\approx ")
		case '∈':
			strings.write_string(b, "\\in ")
		case '∑':
			strings.write_string(b, "\\sum ")
		case '∏':
			strings.write_string(b, "\\prod ")
		case '∫':
			strings.write_string(b, "\\int ")
		case '∮':
			strings.write_string(b, "\\oint ")
		case 'α':
			strings.write_string(b, "\\alpha ")
		case 'β':
			strings.write_string(b, "\\beta ")
		case 'γ':
			strings.write_string(b, "\\gamma ")
		case 'δ':
			strings.write_string(b, "\\delta ")
		case 'θ':
			strings.write_string(b, "\\theta ")
		case 'λ':
			strings.write_string(b, "\\lambda ")
		case 'μ':
			strings.write_string(b, "\\mu ")
		case 'π':
			strings.write_string(b, "\\pi ")
		case 'ρ':
			strings.write_string(b, "\\rho ")
		case 'σ':
			strings.write_string(b, "\\sigma ")
		case 'Σ':
			strings.write_string(b, "\\Sigma ")
		case 'φ', 'ϕ':
			strings.write_string(b, "\\phi ")
		case 'ω':
			strings.write_string(b, "\\omega ")
		case:
			strings.write_rune(b, r)
		}
	}
}

@(private = "file")
emit_mathml_children :: proc(doc: ^Document, id: Node_ID, b: ^strings.Builder) {
	child := doc.nodes[id].first_child
	for child != NO_NODE {
		emit_mathml_tex(doc, child, b)
		child = doc.nodes[child].next
	}
}

next_elem_child :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	cur := id
	for cur != NO_NODE {
		if doc.nodes[cur].kind == .Element {
			return cur
		}
		cur = doc.nodes[cur].next
	}
	return NO_NODE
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
	if ordered && emit_footnote_list(w, id) {
		return
	}
	if !ordered && emit_arxiv_biblist(w, id) {
		return
	}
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

	cap_ch := w.doc.nodes[table_id].first_child
	for cap_ch != NO_NODE {
		if w.doc.nodes[cap_ch].kind == .Element && w.doc.nodes[cap_ch].tag == "caption" {
			ensure_blank_line(w)
			emit_children(w, cap_ch)
			ensure_blank_line(w)
			break
		}
		cap_ch = w.doc.nodes[cap_ch].next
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
	// Flatten single-column layout tables (no <thead>/<th>) instead of emitting a 1-col Markdown table.
	if max_cols == 1 &&
	   find_first_tag(w.doc, table_id, "thead") == NO_NODE &&
	   find_first_tag(w.doc, table_id, "th") == NO_NODE {
		emit_children(w, table_id)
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
	prev_was_line := false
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
				if !prev_was_line {
					strings.write_byte(b, '\n')
				}
				prev_was_line = false
			} else if n.tag != "script" &&
			   n.tag != "style" &&
			   n.tag != "button" &&
			   !is_code_gutter_element(doc, child) {
				// Two-child div/span where child 0 is an all-digits line number gutter
				if code_child, ok := two_child_gutter_code(doc, child); ok {
					collect_raw_text_walk(doc, code_child, sanitize, b)
					if n.next != NO_NODE && len(b.buf) > 0 && b.buf[len(b.buf) - 1] != '\n' {
						strings.write_byte(b, '\n')
					}
					prev_was_line = true
				} else {
					is_line := is_code_line_element(doc, child)
					collect_raw_text_walk(doc, child, sanitize, b)
					if is_line &&
					   n.next != NO_NODE &&
					   len(b.buf) > 0 &&
					   b.buf[len(b.buf) - 1] != '\n' {
						strings.write_byte(b, '\n')
					}
					prev_was_line = is_line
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

@(private = "file")
percent_encode_non_ascii :: proc(s: string, allocator := context.allocator) -> string {
	has_non_ascii := false
	for i in 0 ..< len(s) {
		if s[i] >= 0x80 {
			has_non_ascii = true
			break
		}
	}
	if !has_non_ascii {
		return strings.clone(s, allocator)
	}
	hex := "0123456789ABCDEF"
	b := strings.builder_make(0, len(s) * 2, allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 0x80 {
			strings.write_byte(&b, '%')
			strings.write_byte(&b, hex[c >> 4])
			strings.write_byte(&b, hex[c & 0x0F])
		} else {
			strings.write_byte(&b, c)
		}
	}
	return strings.to_string(b)
}

resolve_url :: proc(base_url: string, raw_href: string, allocator := context.allocator) -> string {
	if len(raw_href) == 0 {
		return ""
	}
	href := percent_encode_non_ascii(raw_href, context.temp_allocator)
	if len(base_url) == 0 ||
	   strings.has_prefix(href, "http://") ||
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
