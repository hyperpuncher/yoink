package yoink

import "base:runtime"
import "core:encoding/entity"
import "core:strings"

Node_ID :: distinct i32
NO_NODE :: Node_ID(-1)

Node_Kind :: enum u8 {
	Document,
	Element,
	Text,
	Comment,
}

Attr :: struct {
	name:  string,
	value: string,
}

Node :: struct {
	kind:        Node_Kind,
	tag:         string, // lowercased tag name for .Element, text for .Text
	parent:      Node_ID,
	first_child: Node_ID,
	last_child:  Node_ID,
	prev:        Node_ID,
	next:        Node_ID,
	attr_start:  i32,
	attr_count:  i32,
}

Document :: struct {
	nodes:     [dynamic]Node,
	attrs:     [dynamic]Attr,
	owned_str: [dynamic]string,
	body:      Node_ID,
	has_math:  bool,
	allocator: runtime.Allocator,
}

doc_destroy :: proc(doc: ^Document) {
	for s in doc.owned_str {
		delete(s, doc.allocator)
	}
	delete(doc.owned_str)
	delete(doc.attrs)
	delete(doc.nodes)
	doc^ = {}
}

doc_root :: proc(doc: ^Document) -> Node_ID {
	return len(doc.nodes) > 0 ? Node_ID(0) : NO_NODE
}

doc_body :: proc(doc: ^Document) -> Node_ID {
	return doc.body
}

node_remove :: proc(doc: ^Document, id: Node_ID) {
	if id == NO_NODE || int(id) >= len(doc.nodes) {
		return
	}
	n := &doc.nodes[id]
	parent_id := n.parent
	if parent_id != NO_NODE {
		p := &doc.nodes[parent_id]
		if n.prev != NO_NODE {
			doc.nodes[n.prev].next = n.next
		} else if p.first_child == id {
			p.first_child = n.next
		}
		if n.next != NO_NODE {
			doc.nodes[n.next].prev = n.prev
		} else if p.last_child == id {
			p.last_child = n.prev
		}
	}
	n.parent = NO_NODE
	n.prev = NO_NODE
	n.next = NO_NODE
}

elem_attr :: proc(doc: ^Document, id: Node_ID, name: string) -> (val: string, ok: bool) {
	if id == NO_NODE {
		return "", false
	}
	n := &doc.nodes[id]
	if n.kind != .Element || n.attr_count == 0 {
		return "", false
	}
	attrs := doc.attrs[n.attr_start:n.attr_start + n.attr_count]
	for a in attrs {
		if a.name == name || strings.equal_fold(a.name, name) {
			return a.value, true
		}
	}
	return "", false
}

parse_html :: proc(html: string, allocator := context.allocator) -> Document {
	doc := Document {
		nodes     = make([dynamic]Node, 0, max(64, len(html) / 24), allocator),
		attrs     = make([dynamic]Attr, 0, max(32, len(html) / 32), allocator),
		owned_str = make([dynamic]string, 0, 64, allocator),
		body      = NO_NODE,
		allocator = allocator,
	}

	root := add_node(&doc, .Document, "")
	stack := make([dynamic]Node_ID, 0, 64, context.temp_allocator)
	append(&stack, root)
	open_p := 0

	i := 0
	n := len(html)
	for i < n {
		if html[i] != '<' {
			start := i
			rel := strings.index_byte(html[i:], '<')
			if rel < 0 {
				i = n
			} else {
				i += rel
			}
			append_text_node(&doc, stack[len(stack) - 1], html[start:i])
			continue
		}

		// Comment <!-- ... -->
		if i + 4 <= n && html[i:i + 4] == "<!--" {
			end := strings.index(html[i + 4:], "-->")
			if end >= 0 {
				i = i + 4 + end + 3
			} else {
				i = n
			}
			continue
		}

		// Doctype / CDATA / declaration <!...> or processing instruction <?...>
		if i + 1 < n && (html[i + 1] == '!' || html[i + 1] == '?') {
			if i + 9 <= n && html[i:i + 9] == "<![CDATA[" {
				end := strings.index(html[i + 9:], "]]>")
				if end >= 0 {
					append_text_node(&doc, stack[len(stack) - 1], html[i + 9:i + 9 + end])
					i = i + 9 + end + 3
					continue
				}
			}
			gt := strings.index_byte(html[i + 2:], '>')
			if gt >= 0 {
				i = i + 2 + gt + 1
			} else {
				i = n
			}
			continue
		}

		// Closing tag </name ...>
		if i + 1 < n && html[i + 1] == '/' {
			j := i + 2
			for j < n && is_tag_name_char(html[j]) {
				j += 1
			}
			tag := html[i + 2:j]
			gt := strings.index_byte(html[j:], '>')
			if gt >= 0 {
				i = j + gt + 1
			} else {
				i = n
			}
			if len(tag) > 0 {
				close_tag(&doc, &stack, tag, &open_p)
			}
			continue
		}

		// Opening tag <name ...>
		if i + 1 < n && is_ascii_alpha(html[i + 1]) {
			j := i + 1
			for j < n && is_tag_name_char(html[j]) {
				j += 1
			}
			tag := to_lower_intern(&doc, html[i + 1:j])
			auto_close_for_open(&doc, &stack, tag, &open_p)

			attr_start := i32(len(doc.attrs))
			self_closing := false
			i = parse_attributes(&doc, html, j, &self_closing)
			attr_count := i32(len(doc.attrs)) - attr_start

			eid := add_node(&doc, .Element, tag)
			doc.nodes[eid].attr_start = attr_start
			doc.nodes[eid].attr_count = attr_count
			append_child(&doc, stack[len(stack) - 1], eid)

			if tag == "body" && doc.body == NO_NODE {
				doc.body = eid
			} else if tag == "math" {
				doc.has_math = true
			}

			if !self_closing && !is_void_tag(tag) {
				if rcdata := is_rcdata_tag(tag); rcdata || is_raw_text_tag(tag) {
					raw_start := i
					raw_end := find_raw_text_end(html, i, tag)
					if raw_end > raw_start {
						if rcdata {
							append_text_node(&doc, eid, html[raw_start:raw_end])
						} else {
							tid := add_node(&doc, .Text, html[raw_start:raw_end])
							append_child(&doc, eid, tid)
						}
					}
					i = skip_closing_tag(html, raw_end)
				} else {
					append(&stack, eid)
					if tag == "p" {
						open_p += 1
					}
				}
			}
			continue
		}

		// Stray '<' treated as literal text
		append_text_node(&doc, stack[len(stack) - 1], "<")
		i += 1
	}

	return doc
}

serialize_html :: proc(doc: ^Document, id: Node_ID, b: ^strings.Builder) {
	if id == NO_NODE {
		return
	}
	n := &doc.nodes[id]
	switch n.kind {
	case .Document:
		child := n.first_child
		for child != NO_NODE {
			serialize_html(doc, child, b)
			child = doc.nodes[child].next
		}
	case .Text:
		write_escaped_html_text(b, n.tag)
	case .Comment:
		return
	case .Element:
		strings.write_byte(b, '<')
		strings.write_string(b, n.tag)
		if n.attr_count > 0 {
			for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
				strings.write_byte(b, ' ')
				strings.write_string(b, a.name)
				strings.write_string(b, "=\"")
				write_escaped_attr_val(b, a.value)
				strings.write_byte(b, '"')
			}
		}
		strings.write_byte(b, '>')
		if is_void_tag(n.tag) {
			return
		}
		raw_text := is_raw_text_tag(n.tag)
		child := n.first_child
		for child != NO_NODE {
			if raw_text && doc.nodes[child].kind == .Text {
				strings.write_string(b, doc.nodes[child].tag)
			} else {
				serialize_html(doc, child, b)
			}
			child = doc.nodes[child].next
		}
		strings.write_string(b, "</")
		strings.write_string(b, n.tag)
		strings.write_byte(b, '>')
	}
}

@(private = "file")
add_node :: proc(doc: ^Document, kind: Node_Kind, tag: string) -> Node_ID {
	id := Node_ID(len(doc.nodes))
	append(
		&doc.nodes,
		Node {
			kind = kind,
			tag = tag,
			parent = NO_NODE,
			first_child = NO_NODE,
			last_child = NO_NODE,
			prev = NO_NODE,
			next = NO_NODE,
		},
	)
	return id
}

@(private = "file")
append_child :: proc(doc: ^Document, parent_id: Node_ID, child_id: Node_ID) {
	p := &doc.nodes[parent_id]
	c := &doc.nodes[child_id]
	c.parent = parent_id
	c.prev = p.last_child
	c.next = NO_NODE
	if p.last_child != NO_NODE {
		doc.nodes[p.last_child].next = child_id
	} else {
		p.first_child = child_id
	}
	p.last_child = child_id
}

@(private = "file")
append_text_node :: proc(doc: ^Document, parent_id: Node_ID, raw: string) {
	if len(raw) == 0 {
		return
	}
	text := decode_entities(doc, raw)
	tid := add_node(doc, .Text, text)
	append_child(doc, parent_id, tid)
}

@(private = "file")
decode_entities :: proc(doc: ^Document, raw: string) -> string {
	first_amp := strings.index_byte(raw, '&')
	if first_amp < 0 {
		return raw
	}
	// Zero-alloc fast path for single common entities (frequent in syntax-highlighted code).
	if first_amp == 0 && raw[len(raw) - 1] == ';' && len(raw) <= 6 {
		switch raw {
		case "&lt;":
			return "<"
		case "&gt;":
			return ">"
		case "&amp;":
			return "&"
		case "&quot;", "&#34;":
			return "\""
		case "&#39;", "&apos;":
			return "'"
		case "&nbsp;":
			return "\u00a0"
		}
	}
	// Fast inline pass when only common entities appear (avoids 2,125-entry table lookup).
	if fast, ok := decode_common_entities(raw, first_amp, doc.allocator); ok {
		append(&doc.owned_str, fast)
		return fast
	}
	decoded, was_alloc, _ := entity.unescape_html(raw, doc.allocator)
	if was_alloc {
		append(&doc.owned_str, decoded)
	}
	return decoded
}

@(private = "file")
decode_common_entities :: proc(
	raw: string,
	first_amp: int,
	allocator: runtime.Allocator,
) -> (
	out: string,
	ok: bool,
) {
	b := strings.builder_make(0, len(raw), allocator)
	i := 0
	n := len(raw)
	amp := first_amp
	for {
		if amp > i {
			strings.write_string(&b, raw[i:amp])
		}
		rest := raw[amp:]
		switch {
		case strings.has_prefix(rest, "&lt;"):
			strings.write_byte(&b, '<')
			i = amp + 4
		case strings.has_prefix(rest, "&gt;"):
			strings.write_byte(&b, '>')
			i = amp + 4
		case strings.has_prefix(rest, "&amp;"):
			strings.write_byte(&b, '&')
			i = amp + 5
		case strings.has_prefix(rest, "&quot;"):
			strings.write_byte(&b, '"')
			i = amp + 6
		case strings.has_prefix(rest, "&#34;"):
			strings.write_byte(&b, '"')
			i = amp + 5
		case strings.has_prefix(rest, "&#39;"):
			strings.write_byte(&b, '\'')
			i = amp + 5
		case strings.has_prefix(rest, "&apos;"):
			strings.write_byte(&b, '\'')
			i = amp + 6
		case strings.has_prefix(rest, "&nbsp;"):
			strings.write_string(&b, "\u00a0")
			i = amp + 6
		case:
			strings.builder_destroy(&b)
			return "", false
		}
		if i >= n {
			return strings.to_string(b), true
		}
		next_rel := strings.index_byte(raw[i:], '&')
		if next_rel < 0 {
			strings.write_string(&b, raw[i:])
			return strings.to_string(b), true
		}
		amp = i + next_rel
	}
}

@(private = "file")
to_lower_intern :: proc(doc: ^Document, s: string) -> string {
	for i in 0 ..< len(s) {
		if s[i] >= 'A' && s[i] <= 'Z' {
			low := strings.to_lower(s, doc.allocator)
			append(&doc.owned_str, low)
			return low
		}
	}
	return s
}

@(private = "file")
parse_attributes :: proc(doc: ^Document, html: string, start: int, self_closing: ^bool) -> int {
	i := start
	n := len(html)
	for i < n {
		for i < n && is_html_ws(html[i]) {
			i += 1
		}
		if i >= n {
			break
		}
		if html[i] == '>' {
			return i + 1
		}
		if html[i] == '/' {
			if i + 1 < n && html[i + 1] == '>' {
				self_closing^ = true
				return i + 2
			}
			i += 1
			continue
		}

		name_start := i
		for i < n && !is_html_ws(html[i]) && html[i] != '=' && html[i] != '>' && html[i] != '/' {
			i += 1
		}
		name := to_lower_intern(doc, html[name_start:i])

		for i < n && is_html_ws(html[i]) {
			i += 1
		}

		val := ""
		if i < n && html[i] == '=' {
			i += 1
			for i < n && is_html_ws(html[i]) {
				i += 1
			}
			if i < n && (html[i] == '"' || html[i] == '\'') {
				q := html[i]
				i += 1
				val_start := i
				rel := strings.index_byte(html[i:], q)
				if rel < 0 {
					i = n
				} else {
					i += rel
				}
				val = decode_entities(doc, html[val_start:i])
				if i < n {
					i += 1
				}
			} else {
				val_start := i
				for i < n && !is_html_ws(html[i]) && html[i] != '>' {
					i += 1
				}
				val = decode_entities(doc, html[val_start:i])
			}
		}

		if len(name) > 0 {
			append(&doc.attrs, Attr{name = name, value = val})
		}
	}
	return n
}

@(private = "file")
pop_stack_to :: proc(doc: ^Document, stack: ^[dynamic]Node_ID, new_len: int, open_p: ^int) {
	if open_p^ > 0 {
		for k := new_len; k < len(stack); k += 1 {
			if doc.nodes[stack[k]].tag == "p" {
				open_p^ -= 1
			}
		}
	}
	resize(stack, new_len)
}

@(private = "file")
close_tag :: proc(doc: ^Document, stack: ^[dynamic]Node_ID, tag: string, open_p: ^int) {
	// Never pop root Document (index 0)
	for k := len(stack) - 1; k >= 1; k -= 1 {
		if strings.equal_fold(doc.nodes[stack[k]].tag, tag) {
			pop_stack_to(doc, stack, k, open_p)
			return
		}
	}
}

@(private = "file")
auto_close_for_open :: proc(doc: ^Document, stack: ^[dynamic]Node_ID, tag: string, open_p: ^int) {
	if len(stack) <= 1 {
		return
	}

	if tag == "body" {
		close_if_open_within(doc, stack, "head", "html", open_p)
		return
	}

	if open_p^ > 0 && closes_paragraph(tag) {
		close_if_open_within(doc, stack, "p", "", open_p)
	}

	switch tag {
	case "li":
		close_if_open_in_scope(doc, stack, {"li"}, {"ul", "ol"}, open_p)
	case "dt", "dd":
		close_if_open_in_scope(doc, stack, {"dt", "dd"}, {"dl"}, open_p)
	case "tr":
		close_if_open_in_scope(
			doc,
			stack,
			{"tr", "td", "th"},
			{"table", "thead", "tbody", "tfoot"},
			open_p,
		)
	case "td", "th":
		close_if_open_in_scope(doc, stack, {"td", "th"}, {"tr", "table"}, open_p)
	case "thead", "tbody", "tfoot":
		close_if_open_in_scope(
			doc,
			stack,
			{"thead", "tbody", "tfoot", "tr", "td", "th"},
			{"table"},
			open_p,
		)
	case "option":
		close_if_open_in_scope(doc, stack, {"option"}, {"select", "optgroup"}, open_p)
	}
}

@(private = "file")
close_if_open_within :: proc(
	doc: ^Document,
	stack: ^[dynamic]Node_ID,
	target: string,
	stop: string,
	open_p: ^int,
) {
	for k := len(stack) - 1; k >= 1; k -= 1 {
		t := doc.nodes[stack[k]].tag
		if t == target {
			pop_stack_to(doc, stack, k, open_p)
			return
		}
		if len(stop) > 0 && t == stop {
			return
		}
		if len(stop) == 0 &&
		   (t == "div" ||
				   t == "section" ||
				   t == "article" ||
				   t == "main" ||
				   t == "body" ||
				   t == "table" ||
				   t == "ul" ||
				   t == "ol" ||
				   t == "li") {
			return
		}
	}
}

@(private = "file")
close_if_open_in_scope :: proc(
	doc: ^Document,
	stack: ^[dynamic]Node_ID,
	targets: []string,
	stops: []string,
	open_p: ^int,
) {
	for k := len(stack) - 1; k >= 1; k -= 1 {
		t := doc.nodes[stack[k]].tag
		for tgt in targets {
			if t == tgt {
				pop_stack_to(doc, stack, k, open_p)
				return
			}
		}
		for s in stops {
			if t == s {
				return
			}
		}
	}
}

@(private = "file")
closes_paragraph :: proc(tag: string) -> bool {
	switch tag {
	case "p",
	     "div",
	     "section",
	     "article",
	     "main",
	     "header",
	     "footer",
	     "nav",
	     "aside",
	     "search",
	     "hgroup",
	     "dialog",
	     "h1",
	     "h2",
	     "h3",
	     "h4",
	     "h5",
	     "h6",
	     "ul",
	     "ol",
	     "li",
	     "dl",
	     "dt",
	     "dd",
	     "table",
	     "blockquote",
	     "pre",
	     "hr",
	     "figure",
	     "figcaption",
	     "address",
	     "details",
	     "form":
		return true
	}
	return false
}

is_void_tag :: proc(tag: string) -> bool {
	switch tag {
	case "area",
	     "base",
	     "br",
	     "col",
	     "embed",
	     "hr",
	     "img",
	     "input",
	     "link",
	     "meta",
	     "param",
	     "source",
	     "track",
	     "wbr":
		return true
	}
	return false
}

@(private = "file")
is_raw_text_tag :: proc(tag: string) -> bool {
	switch tag {
	case "script", "style", "xmp":
		return true
	}
	return false
}

@(private = "file")
is_rcdata_tag :: proc(tag: string) -> bool {
	return tag == "title" || tag == "textarea"
}

@(private = "file")
find_raw_text_end :: proc(html: string, start: int, tag: string) -> int {
	i := start
	n := len(html)
	tlen := len(tag)
	for i < n {
		rel := strings.index_byte(html[i:], '<')
		if rel < 0 {
			return n
		}
		pos := i + rel
		if pos + 2 + tlen <= n &&
		   html[pos + 1] == '/' &&
		   strings.equal_fold(html[pos + 2:pos + 2 + tlen], tag) {
			after := pos + 2 + tlen
			if after == n || is_html_ws(html[after]) || html[after] == '>' || html[after] == '/' {
				return pos
			}
		}
		i = pos + 1
	}
	return n
}

@(private = "file")
skip_closing_tag :: proc(html: string, pos: int) -> int {
	if pos >= len(html) {
		return len(html)
	}
	gt := strings.index_byte(html[pos:], '>')
	if gt < 0 {
		return len(html)
	}
	return pos + gt + 1
}

@(private = "file")
CHAR_WS :: u8(1 << 0)
@(private = "file")
CHAR_ALPHA :: u8(1 << 1)
@(private = "file")
CHAR_TAG :: u8(1 << 2)

@(private = "file", rodata)
ASCII_TABLE := [256]u8 {
	' '  = CHAR_WS,
	'\t' = CHAR_WS,
	'\n' = CHAR_WS,
	'\r' = CHAR_WS,
	'\f' = CHAR_WS,
	'a' ..= 'z'     = CHAR_ALPHA | CHAR_TAG,
	'A' ..= 'Z'     = CHAR_ALPHA | CHAR_TAG,
	'0' ..= '9'     = CHAR_TAG,
	'-'  = CHAR_TAG,
	'_'  = CHAR_TAG,
	':'  = CHAR_TAG,
}

@(private = "file")
is_html_ws :: #force_inline proc(c: u8) -> bool {
	return (ASCII_TABLE[c] & CHAR_WS) != 0
}

@(private = "file")
is_ascii_alpha :: #force_inline proc(c: u8) -> bool {
	return (ASCII_TABLE[c] & CHAR_ALPHA) != 0
}

@(private = "file")
is_tag_name_char :: #force_inline proc(c: u8) -> bool {
	return (ASCII_TABLE[c] & CHAR_TAG) != 0
}

write_escaped_html_text :: proc(b: ^strings.Builder, s: string) {
	if !strings.contains_any(s, "&<>") {
		strings.write_string(b, s)
		return
	}
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			strings.write_string(b, "&amp;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case:
			strings.write_byte(b, s[i])
		}
	}
}

write_escaped_attr_val :: proc(b: ^strings.Builder, s: string) {
	if !strings.contains_any(s, "&\"") {
		strings.write_string(b, s)
		return
	}
	for i in 0 ..< len(s) {
		switch s[i] {
		case '&':
			strings.write_string(b, "&amp;")
		case '"':
			strings.write_string(b, "&quot;")
		case:
			strings.write_byte(b, s[i])
		}
	}
}

is_sub_heading_tag :: #force_inline proc(tag: string) -> bool {
	return len(tag) == 2 && tag[0] == 'h' && tag[1] >= '2' && tag[1] <= '6'
}

any_prefix_fold :: proc(s: string, prefixes: ..string) -> bool {
	for p in prefixes {
		if has_prefix_fold(s, p) {
			return true
		}
	}
	return false
}

any_contains_fold :: proc(s: string, needles: ..string) -> bool {
	for n in needles {
		if contains_fold(s, n) {
			return true
		}
	}
	return false
}

has_any_class :: proc(doc: ^Document, id: Node_ID, classes: ..string) -> bool {
	cls := elem_attr(doc, id, "class") or_return
	for tok in strings.fields_iterator(&cls) {
		for want in classes {
			if strings.equal_fold(tok, want) {
				return true
			}
		}
	}
	return false
}

node_text_trimmed :: proc(
	doc: ^Document,
	id: Node_ID,
	sanitize := true,
	allocator := context.temp_allocator,
) -> string {
	return strings.trim_space(collect_raw_text(doc, id, sanitize, allocator))
}
