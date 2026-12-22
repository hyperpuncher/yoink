package yoink

import "core:strings"
import "core:unicode"

// Remove noise tags, HTML comments, and CSS/ARIA-hidden elements in place.
// When keep_large_hidden is true (sparse SSR/SPA fallback), preserves hidden/aria-hidden
// containers with >= MAIN_MIN_TEXT_BYTES of prose while still stripping scripts, styles, and tiny hidden snippets.
sanitize_dom :: proc(doc: ^Document, root: Node_ID, keep_large_hidden := false) {
	if root == NO_NODE {
		return
	}
	child := doc.nodes[root].first_child
	for child != NO_NODE {
		next := doc.nodes[child].next
		switch doc.nodes[child].kind {
		case .Comment:
			node_remove(doc, child)
		case .Element:
			tag := doc.nodes[child].tag
			if tag == "noscript" {
				if !keep_only_noscript_imgs(doc, child) {
					node_remove(doc, child)
				}
			} else if is_always_noise_tag(doc, child) {
				node_remove(doc, child)
			} else if is_hidden_element(doc, child) &&
			   !should_preserve_hidden(doc, child) &&
			   !(tag == "svg" && is_content_svg(doc, child)) {
				if keep_large_hidden && has_at_least_text_bytes(doc, child, MAIN_MIN_TEXT_BYTES) {
					sanitize_dom(doc, child, true)
				} else {
					node_remove(doc, child)
				}
			} else {
				sanitize_dom(doc, child, keep_large_hidden)
			}
		case .Text, .Document:
		}
		child = next
	}
}

@(private = "file")
keep_only_noscript_imgs :: proc(doc: ^Document, id: Node_ID) -> bool {
	// Skip <noscript><img> fallback when its parent (e.g. <figure>/<div>) already has a real <img> sibling.
	if p := doc.nodes[id].parent;
	   p != NO_NODE &&
	   doc.nodes[p].tag != "body" &&
	   doc.nodes[p].tag != "main" &&
	   doc.nodes[p].tag != "article" {
		sib := doc.nodes[p].first_child
		for sib != NO_NODE {
			if sib != id && doc.nodes[sib].kind == .Element {
				img := doc.nodes[sib].tag == "img" ? sib : find_first_tag(doc, sib, "img")
				if img != NO_NODE && len(resolve_image_src(doc, img)) > 0 {
					return false
				}
			}
			sib = doc.nodes[sib].next
		}
	}
	kept := false
	child := doc.nodes[id].first_child
	for child != NO_NODE {
		next := doc.nodes[child].next
		n := &doc.nodes[child]
		if n.kind == .Element && n.tag == "img" && !is_noise_or_hidden_element(doc, child) {
			kept = true
		} else {
			node_remove(doc, child)
		}
		child = next
	}
	return kept
}

is_open_shadow_template :: proc(doc: ^Document, id: Node_ID) -> bool {
	if mode, ok := elem_attr(doc, id, "shadowrootmode"); ok {
		return strings.equal_fold(strings.trim_space(mode), "open")
	}
	return false
}

parse_px_int :: proc(s: string) -> int {
	t := strings.trim_space(s)
	if strings.has_suffix(t, "px") {
		t = strings.trim_space(t[:len(t) - 2])
	}
	if len(t) == 0 {
		return 0
	}
	val := 0
	for i in 0 ..< len(t) {
		c := t[i]
		if c >= '0' && c <= '9' {
			val = val * 10 + int(c - '0')
		} else if c == '.' && i > 0 {
			break
		} else {
			return 0
		}
	}
	return val
}

is_content_svg :: proc(doc: ^Document, id: Node_ID) -> bool {
	w_str, has_w := elem_attr(doc, id, "width")
	h_str, has_h := elem_attr(doc, id, "height")
	if has_w && (strings.contains(w_str, "em") || strings.contains(w_str, "ex")) {
		return false
	}
	if has_w && has_h && parse_px_int(w_str) >= 100 && parse_px_int(h_str) >= 50 {
		return true
	}
	if !has_w && !has_h {
		// Reject icon SVGs inside links, buttons, headings, or admonition/icon wrappers
		p := doc.nodes[id].parent
		for depth := 0; p != NO_NODE && depth < 4; depth += 1 {
			pn := &doc.nodes[p]
			if pn.tag == "a" ||
			   pn.tag == "button" ||
			   pn.tag == "h1" ||
			   pn.tag == "h2" ||
			   pn.tag == "h3" {
				return false
			}
			if cls, cok := elem_attr(doc, p, "class");
			   cok &&
			   (contains_fold(cls, "icon") ||
					   contains_fold(cls, "admonition") ||
					   contains_fold(cls, "callout") ||
					   contains_fold(cls, "lightbox")) {
				return false
			}
			p = pn.parent
		}
	}
	if (!has_w && !has_h) || (has_w && strings.has_suffix(strings.trim_space(w_str), "%")) {
		if vb, ok := elem_attr(doc, id, "viewbox"); ok {
			it := vb
			nums: [4]int
			n := 0
			for tok in strings.fields_iterator(&it) {
				if n < 4 {
					nums[n] = parse_px_int(tok)
					n += 1
				}
			}
			if n == 4 && nums[2] >= 100 && nums[3] >= 50 {
				return true
			}
		}
	}
	return false
}

is_math_script :: proc(doc: ^Document, id: Node_ID) -> bool {
	if typ, ok := elem_attr(doc, id, "type"); ok {
		return contains_fold(typ, "math/tex")
	}
	return false
}

is_always_noise_tag :: proc(doc: ^Document, id: Node_ID) -> bool {
	switch doc.nodes[id].tag {
	case "script":
		return !is_math_script(doc, id)
	case "style", "noscript":
		return true
	case "svg":
		return !is_content_svg(doc, id)
	case "template":
		return !is_open_shadow_template(doc, id)
	}
	return false
}

// Zero-allocation ASCII case-insensitive substring match.
contains_fold :: proc(s: string, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(s) {
		return false
	}
	limit := len(s) - len(needle)
	for i in 0 ..= limit {
		if strings.equal_fold(s[i:i + len(needle)], needle) {
			return true
		}
	}
	return false
}

is_footnote_element :: proc(doc: ^Document, id: Node_ID) -> bool {
	n := &doc.nodes[id]
	if n.attr_count > 0 {
		for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
			switch a.name {
			case "role":
				r := strings.trim_space(a.value)
				if strings.equal_fold(r, "doc-endnotes") ||
				   strings.equal_fold(r, "doc-endnote") ||
				   strings.equal_fold(r, "doc-footnote") {
					return true
				}
			case "class":
				if contains_fold(a.value, "footnote") || contains_fold(a.value, "fna-content") {
					return true
				}
			}
		}
	}
	return n.tag == "aside" && find_first_tag(doc, id, "ol") != NO_NODE
}

should_preserve_hidden :: proc(doc: ^Document, id: Node_ID) -> bool {
	if is_footnote_element(doc, id) {
		return true
	}
	n := &doc.nodes[id]
	if n.tag == "math" {
		return true
	}
	if n.tag == "div" {
		if el_id, ok := elem_attr(doc, id, "id");
		   ok &&
		   len(el_id) >= 3 &&
		   el_id[0] == 'S' &&
		   el_id[1] == ':' &&
		   is_ascii_digits(el_id[2:]) {
			return true
		}
	}
	if cls, ok := elem_attr(doc, id, "class"); ok {
		if contains_fold(cls, "callout-content") ||
		   contains_fold(cls, "katex-mathml") ||
		   contains_fold(cls, "mjx_assistive_mathml") {
			return true
		}
	}
	if doc.has_math {
		return find_first_tag(doc, id, "math") != NO_NODE
	}
	return false
}

is_noise_or_hidden_element :: proc(doc: ^Document, id: Node_ID) -> bool {
	return is_always_noise_tag(doc, id) || is_hidden_element(doc, id)
}

is_hidden_element :: proc(doc: ^Document, id: Node_ID) -> bool {
	n := &doc.nodes[id]
	is_dialog := n.tag == "dialog"
	if n.attr_count == 0 {
		return is_dialog
	}

	has_open := false
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "hidden":
			if !strings.equal_fold(strings.trim_space(a.value), "until-found") {
				return true
			}
		case "popover":
			return true
		case "open":
			has_open = true
		case "aria-hidden":
			if strings.equal_fold(strings.trim_space(a.value), "true") {
				return true
			}
		case "style":
			if style_hides_element(a.value) {
				return true
			}
		case "class":
			if class_hides_element(a.value) {
				return true
			}
		}
	}
	return is_dialog && !has_open
}

// Detect Tailwind/utility hidden classes ("hidden", "invisible", "md:hidden", "sm:hidden")
// unless paired with a responsive show class ("md:block", "lg:flex", "sm:grid", etc.).
@(private = "file")
class_hides_element :: proc(cls: string) -> bool {
	if len(cls) == 0 {
		return false
	}
	has_hide := false
	it := cls
	for tok in strings.fields_iterator(&it) {
		if colon := strings.last_index_byte(tok, ':'); colon >= 0 {
			val := tok[colon + 1:]
			if val == "block" ||
			   val == "inline-block" ||
			   val == "inline" ||
			   val == "flex" ||
			   val == "inline-flex" ||
			   val == "grid" ||
			   val == "table" ||
			   val == "contents" ||
			   val == "visible" {
				return false
			}
			if !strings.contains_any(tok, "[") &&
			   !contains_fold(tok, "empty:") &&
			   (val == "hidden" || val == "invisible") {
				has_hide = true
			}
		} else if tok == "hidden" || tok == "invisible" {
			has_hide = true
		}
	}
	return has_hide
}

// Parse inline CSS style declarations safely, ignoring comments, quoted strings, and url().
// Matches Scrapling's --ai-targeted hiding rules:
//   display: none
//   visibility: hidden
//   opacity | font-size | height | width | max-height | max-width : 0 (any unit/format)
style_hides_element :: proc(raw_style: string) -> bool {
	if len(raw_style) == 0 {
		return false
	}

	cleaned := raw_style
	if strings.contains_any(raw_style, "/\"'\\\r\f(") {
		cleaned = strip_css_tokens(raw_style)
	}
	it := cleaned
	for decl in strings.split_iterator(&it, ";") {
		prop, sep, val := strings.partition(decl, ":")
		if len(sep) == 0 {
			continue
		}
		prop = trim_css_ws(prop)
		val = strip_important(trim_css_ws(val))
		if len(prop) == 0 || len(val) == 0 {
			continue
		}

		if strings.equal_fold(prop, "display") && strings.equal_fold(val, "none") {
			return true
		}
		if strings.equal_fold(prop, "visibility") &&
		   (strings.equal_fold(val, "hidden") || strings.equal_fold(val, "collapse")) {
			return true
		}
		if strings.equal_fold(prop, "content-visibility") && strings.equal_fold(val, "hidden") {
			return true
		}
		if is_zero_hiding_prop(prop) && is_css_zero_value(val) {
			return true
		}
	}

	return false
}

@(private = "file")
strip_css_tokens :: proc(raw_style: string) -> string {
	b := strings.builder_make(0, len(raw_style), context.temp_allocator)
	i := 0
	n := len(raw_style)
	for i < n {
		ch := raw_style[i]
		// Normalize CRLF / CR / FF to LF
		if ch == '\r' {
			strings.write_byte(&b, '\n')
			if i + 1 < n && raw_style[i + 1] == '\n' {
				i += 2
			} else {
				i += 1
			}
			continue
		}
		if ch == '\f' {
			strings.write_byte(&b, '\n')
			i += 1
			continue
		}
		// CSS escape
		if ch == '\\' && i + 1 < n {
			strings.write_byte(&b, ch)
			strings.write_byte(&b, raw_style[i + 1])
			i += 2
			continue
		}
		// CSS comment /* ... */
		if ch == '/' && i + 1 < n && raw_style[i + 1] == '*' {
			i += 2
			for i + 1 < n && !(raw_style[i] == '*' && raw_style[i + 1] == '/') {
				i += 1
			}
			if i + 1 < n {
				i += 2
			} else {
				i = n
			}
			strings.write_byte(&b, ' ')
			continue
		}
		// Quoted string
		if ch == '"' || ch == '\'' {
			quote := ch
			i += 1
			for i < n {
				c := raw_style[i]
				if c == '\\' && i + 1 < n {
					i += 2
					continue
				}
				if c == quote {
					i += 1
					break
				}
				if c == '\n' || c == '\r' || c == '\f' {
					break
				}
				i += 1
			}
			strings.write_string(&b, "\"\"")
			continue
		}
		// Unquoted url(...)
		if (ch == 'u' || ch == 'U') &&
		   i + 4 <= n &&
		   (i == 0 || !is_ident_char(raw_style[i - 1])) &&
		   strings.equal_fold(raw_style[i:i + 4], "url(") {
			j := i + 4
			for j < n && (raw_style[j] == ' ' || raw_style[j] == '\t' || raw_style[j] == '\n') {
				j += 1
			}
			if j < n && raw_style[j] != '"' && raw_style[j] != '\'' {
				for j < n {
					if raw_style[j] == '\\' && j + 1 < n {
						j += 2
						continue
					}
					if raw_style[j] == ')' {
						j += 1
						break
					}
					j += 1
				}
				i = j
				strings.write_string(&b, "\"\"")
				continue
			}
		}

		strings.write_byte(&b, ch)
		i += 1
	}

	return strings.to_string(b)
}

@(private = "file")
is_ident_char :: proc(c: u8) -> bool {
	return(
		(c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') ||
		c == '_' ||
		c == '-' \
	)
}

@(private = "file")
trim_css_ws :: proc(s: string) -> string {
	return strings.trim(s, " \t\n\r")
}

@(private = "file")
strip_important :: proc(s: string) -> string {
	trimmed := trim_css_ws(s)
	if len(trimmed) < 10 {
		return trimmed
	}
	suffix := trimmed[len(trimmed) - 9:]
	if !strings.equal_fold(suffix, "important") {
		return trimmed
	}
	rest := trim_css_ws(trimmed[:len(trimmed) - 9])
	if len(rest) > 0 && rest[len(rest) - 1] == '!' {
		return trim_css_ws(rest[:len(rest) - 1])
	}
	return trimmed
}

@(private = "file")
is_zero_hiding_prop :: proc(prop: string) -> bool {
	return(
		strings.equal_fold(prop, "opacity") ||
		strings.equal_fold(prop, "font-size") ||
		strings.equal_fold(prop, "height") ||
		strings.equal_fold(prop, "width") ||
		strings.equal_fold(prop, "max-height") ||
		strings.equal_fold(prop, "max-width") \
	)
}

@(private = "file")
is_css_zero_value :: proc(val: string) -> bool {
	if len(val) == 0 {
		return false
	}
	i := 0
	n := len(val)
	if val[i] == '+' || val[i] == '-' {
		i += 1
	}
	if i >= n {
		return false
	}

	saw_zero := false
	if val[i] == '.' {
		i += 1
		if i >= n || val[i] != '0' {
			return false
		}
		for i < n && val[i] == '0' {
			saw_zero = true
			i += 1
		}
	} else {
		if val[i] != '0' {
			return false
		}
		for i < n && val[i] == '0' {
			saw_zero = true
			i += 1
		}
		if i < n && val[i] == '.' {
			i += 1
			if i >= n || val[i] != '0' {
				return false
			}
			for i < n && val[i] == '0' {
				i += 1
			}
		}
	}

	if !saw_zero {
		return false
	}

	if i < n && (val[i] == 'e' || val[i] == 'E') {
		j := i + 1
		if j < n && (val[j] == '+' || val[j] == '-') {
			j += 1
		}
		if j < n && val[j] >= '0' && val[j] <= '9' {
			for j < n && val[j] >= '0' && val[j] <= '9' {
				j += 1
			}
			i = j
		}
	}

	for i < n {
		c := val[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '%' {
			i += 1
		} else {
			return false
		}
	}

	return true
}

// Strip zero-width Unicode chars and XML-incompatible control chars.
// Preserves ZWNJ (U+200C) after Arabic/Persian/Indic letters where it is orthographic.
strip_invisible_chars :: proc(input: string, allocator := context.allocator) -> string {
	has_forbidden := false
	prev: rune
	for r in input {
		if should_strip_rune(r, prev) {
			has_forbidden = true
			break
		}
		prev = r
	}
	if !has_forbidden {
		return strings.clone(input, allocator)
	}
	b := strings.builder_make(0, len(input), allocator)
	prev = 0
	for r in input {
		if should_strip_rune(r, prev) {
			continue
		}
		strings.write_rune(&b, r)
		prev = r
	}
	return strings.to_string(b)
}

should_strip_rune :: proc(r: rune, prev: rune = 0) -> bool {
	if r == unicode.ZERO_WIDTH_NON_JOINER && prev >= 0x0600 && prev <= 0x1CFF {
		return false
	}
	switch r {
	case unicode.ZERO_WIDTH_SPACE,
	     unicode.ZERO_WIDTH_NON_JOINER,
	     unicode.ZERO_WIDTH_JOINER,
	     unicode.WORD_JOINER,
	     '\ufeff',
	     '\u180e',
	     0x00 ..=
	     0x08,
	     0x0b,
	     0x0c,
	     0x0e ..=
	     0x1f:
		return true
	}
	return false
}
