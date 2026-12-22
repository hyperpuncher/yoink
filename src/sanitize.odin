package yoink

import "core:strings"
import "core:unicode"

// Remove noise tags, HTML comments, and CSS/ARIA-hidden elements in place.
sanitize_dom :: proc(doc: ^Document, root: Node_ID) {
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
			if doc.nodes[child].tag == "noscript" {
				if !keep_only_noscript_imgs(doc, child) {
					node_remove(doc, child)
				}
			} else if is_noise_or_hidden_element(doc, child) {
				node_remove(doc, child)
			} else {
				sanitize_dom(doc, child)
			}
		case .Text, .Document:
		}
		child = next
	}
}

@(private = "file")
keep_only_noscript_imgs :: proc(doc: ^Document, id: Node_ID) -> bool {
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

is_noise_or_hidden_element :: proc(doc: ^Document, id: Node_ID) -> bool {
	n := &doc.nodes[id]
	is_dialog := false
	switch n.tag {
	case "script", "style", "noscript", "svg":
		return true
	case "template":
		return !is_open_shadow_template(doc, id)
	case "dialog":
		is_dialog = true
	}

	if n.attr_count == 0 {
		return is_dialog
	}

	has_open := false
	for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
		switch a.name {
		case "hidden", "popover":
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
		}
	}
	return is_dialog && !has_open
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
