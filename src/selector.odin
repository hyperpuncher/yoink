package yoink

import "core:strings"

Select_Error :: enum {
	None,
	Invalid_Selector,
}

@(private = "file")
Combinator :: enum u8 {
	None,
	Descendant, // A B
	Child, // A > B
	Adjacent, // A + B
	Sibling, // A ~ B
}

@(private = "file")
Attr_Op :: enum u8 {
	Exists, // [a]
	Equals, // [a=v]
	Includes, // [a~=v]
	Dash, // [a|=v]
	Prefix, // [a^=v]
	Suffix, // [a$=v]
	Substring, // [a*=v]
}

@(private = "file")
Attr_Matcher :: struct {
	name:             string,
	op:               Attr_Op,
	value:            string,
	case_insensitive: bool,
}

@(private = "file")
Pseudo_Kind :: enum u8 {
	First_Child,
	Last_Child,
	Empty,
	Root,
}

@(private = "file")
Compound_Selector :: struct {
	tag:       string, // "" or "*" matches any tag
	id:        string,
	classes:   [dynamic]string,
	attrs:     [dynamic]Attr_Matcher,
	pseudos:   [dynamic]Pseudo_Kind,
	negations: [dynamic]Compound_Selector,
}

@(private = "file")
Complex_Part :: struct {
	compound:   Compound_Selector,
	combinator: Combinator, // combinator between previous part and this part
}

@(private = "file")
Complex_Selector :: [dynamic]Complex_Part

@(private = "file")
Selector_Parser :: struct {
	src: string,
	pos: int,
}

select_nodes :: proc(
	doc: ^Document,
	root: Node_ID,
	selector_str: string,
	allocator := context.allocator,
) -> (
	matches: [dynamic]Node_ID,
	err: Select_Error,
) {
	trimmed := strings.trim_space(selector_str)
	if len(trimmed) == 0 {
		return nil, .Invalid_Selector
	}

	p := Selector_Parser {
		src = trimmed,
	}
	list, ok := parse_selector_list(&p)
	if !ok || len(list) == 0 {
		return nil, .Invalid_Selector
	}

	matches = make([dynamic]Node_ID, allocator)
	walk_select(doc, root, root, list[:], &matches)
	return matches, .None
}

@(private = "file")
walk_select :: proc(
	doc: ^Document,
	root: Node_ID,
	node: Node_ID,
	list: []Complex_Selector,
	matches: ^[dynamic]Node_ID,
) {
	if node == NO_NODE {
		return
	}
	if doc.nodes[node].kind == .Element {
		for sel in list {
			if matches_complex(doc, root, node, sel[:]) {
				append(matches, node)
				break
			}
		}
	}
	child := doc.nodes[node].first_child
	for child != NO_NODE {
		walk_select(doc, root, child, list, matches)
		child = doc.nodes[child].next
	}
}

@(private = "file")
matches_complex :: proc(
	doc: ^Document,
	root: Node_ID,
	node: Node_ID,
	parts: []Complex_Part,
) -> bool {
	if len(parts) == 0 {
		return false
	}
	return match_part_rev(doc, root, node, parts, len(parts) - 1)
}

@(private = "file")
match_part_rev :: proc(
	doc: ^Document,
	root: Node_ID,
	node: Node_ID,
	parts: []Complex_Part,
	idx: int,
) -> bool {
	if !matches_compound(doc, root, node, &parts[idx].compound) {
		return false
	}
	if idx == 0 {
		return true
	}

	switch parts[idx].combinator {
	case .Child:
		p := doc.nodes[node].parent
		if p == NO_NODE || doc.nodes[p].kind != .Element {
			return false
		}
		return match_part_rev(doc, root, p, parts, idx - 1)

	case .Descendant:
		p := doc.nodes[node].parent
		for p != NO_NODE {
			if doc.nodes[p].kind == .Element && match_part_rev(doc, root, p, parts, idx - 1) {
				return true
			}
			if p == root {
				break
			}
			p = doc.nodes[p].parent
		}
		return false

	case .Adjacent:
		prev := prev_element_sibling(doc, node)
		if prev == NO_NODE {
			return false
		}
		return match_part_rev(doc, root, prev, parts, idx - 1)

	case .Sibling:
		prev := prev_element_sibling(doc, node)
		for prev != NO_NODE {
			if match_part_rev(doc, root, prev, parts, idx - 1) {
				return true
			}
			prev = prev_element_sibling(doc, prev)
		}
		return false

	case .None:
		return false
	}
	return false
}

@(private = "file")
matches_compound :: proc(
	doc: ^Document,
	root: Node_ID,
	node: Node_ID,
	c: ^Compound_Selector,
) -> bool {
	n := &doc.nodes[node]
	if n.kind != .Element {
		return false
	}
	if len(c.tag) > 0 && c.tag != "*" && !strings.equal_fold(n.tag, c.tag) {
		return false
	}
	if len(c.id) > 0 {
		id_val, ok := elem_attr(doc, node, "id")
		if !ok || id_val != c.id {
			return false
		}
	}
	if len(c.classes) > 0 {
		cls_val, ok := elem_attr(doc, node, "class")
		if !ok {
			return false
		}
		for want in c.classes {
			if !has_whitespace_token(cls_val, want) {
				return false
			}
		}
	}
	for a in c.attrs {
		if !matches_attr(doc, node, a) {
			return false
		}
	}
	for ps in c.pseudos {
		switch ps {
		case .First_Child:
			if prev_element_sibling(doc, node) != NO_NODE {
				return false
			}
		case .Last_Child:
			if next_element_sibling(doc, node) != NO_NODE {
				return false
			}
		case .Empty:
			if n.first_child != NO_NODE {
				return false
			}
		case .Root:
			if node != root && n.parent != NO_NODE && doc.nodes[n.parent].kind != .Document {
				return false
			}
		}
	}
	for &neg in c.negations {
		if matches_compound(doc, root, node, &neg) {
			return false
		}
	}
	return true
}

@(private = "file")
matches_attr :: proc(doc: ^Document, node: Node_ID, a: Attr_Matcher) -> bool {
	val, ok := elem_attr(doc, node, a.name)
	if !ok {
		return false
	}
	switch a.op {
	case .Exists:
		return true
	case .Equals:
		return a.case_insensitive ? strings.equal_fold(val, a.value) : val == a.value
	case .Includes:
		if len(a.value) == 0 {
			return false
		}
		it := val
		for tok in strings.fields_iterator(&it) {
			if a.case_insensitive ? strings.equal_fold(tok, a.value) : tok == a.value {
				return true
			}
		}
		return false
	case .Dash:
		if a.case_insensitive {
			return(
				strings.equal_fold(val, a.value) ||
				(len(val) > len(a.value) &&
						val[len(a.value)] == '-' &&
						strings.equal_fold(val[:len(a.value)], a.value)) \
			)
		}
		return(
			val == a.value ||
			(len(val) > len(a.value) &&
					val[len(a.value)] == '-' &&
					val[:len(a.value)] == a.value) \
		)
	case .Prefix:
		if len(a.value) == 0 {
			return false
		}
		return(
			a.case_insensitive ? has_prefix_fold(val, a.value) : strings.has_prefix(val, a.value) \
		)
	case .Suffix:
		if len(a.value) == 0 || len(val) < len(a.value) {
			return false
		}
		tail := val[len(val) - len(a.value):]
		return a.case_insensitive ? strings.equal_fold(tail, a.value) : tail == a.value
	case .Substring:
		if len(a.value) == 0 {
			return false
		}
		if a.case_insensitive {
			return strings.contains(
				strings.to_lower(val, context.temp_allocator),
				strings.to_lower(a.value, context.temp_allocator),
			)
		}
		return strings.contains(val, a.value)
	}
	return false
}

@(private = "file")
has_whitespace_token :: proc(list: string, want: string) -> bool {
	it := list
	for tok in strings.fields_iterator(&it) {
		if tok == want {
			return true
		}
	}
	return false
}

@(private = "file")
prev_element_sibling :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	cur := doc.nodes[id].prev
	for cur != NO_NODE {
		if doc.nodes[cur].kind == .Element {
			return cur
		}
		cur = doc.nodes[cur].prev
	}
	return NO_NODE
}

@(private = "file")
next_element_sibling :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	cur := doc.nodes[id].next
	for cur != NO_NODE {
		if doc.nodes[cur].kind == .Element {
			return cur
		}
		cur = doc.nodes[cur].next
	}
	return NO_NODE
}

// --- Parser (uses context.temp_allocator) ---

@(private = "file")
parse_selector_list :: proc(p: ^Selector_Parser) -> (list: [dynamic]Complex_Selector, ok: bool) {
	list = make([dynamic]Complex_Selector, context.temp_allocator)
	for {
		skip_ws(p)
		sel, sok := parse_complex(p)
		if !sok {
			return nil, false
		}
		append(&list, sel)
		skip_ws(p)
		if p.pos >= len(p.src) {
			return list, true
		}
		if p.src[p.pos] == ',' {
			p.pos += 1
			continue
		}
		return nil, false
	}
}

@(private = "file")
parse_complex :: proc(p: ^Selector_Parser) -> (parts: Complex_Selector, ok: bool) {
	parts = make(Complex_Selector, context.temp_allocator)
	first, fok := parse_compound(p)
	if !fok {
		return nil, false
	}
	append(&parts, Complex_Part{compound = first, combinator = .None})

	for {
		ws := skip_ws(p)
		if p.pos >= len(p.src) || p.src[p.pos] == ',' || p.src[p.pos] == ')' {
			return parts, true
		}

		comb := Combinator.None
		switch p.src[p.pos] {
		case '>':
			comb = .Child
			p.pos += 1
			skip_ws(p)
		case '+':
			comb = .Adjacent
			p.pos += 1
			skip_ws(p)
		case '~':
			comb = .Sibling
			p.pos += 1
			skip_ws(p)
		case:
			if ws {
				comb = .Descendant
			} else {
				return nil, false
			}
		}

		next, nok := parse_compound(p)
		if !nok {
			return nil, false
		}
		append(&parts, Complex_Part{compound = next, combinator = comb})
	}
}

@(private = "file")
parse_compound :: proc(p: ^Selector_Parser) -> (c: Compound_Selector, ok: bool) {
	c.classes = make([dynamic]string, context.temp_allocator)
	c.attrs = make([dynamic]Attr_Matcher, context.temp_allocator)
	c.pseudos = make([dynamic]Pseudo_Kind, context.temp_allocator)
	c.negations = make([dynamic]Compound_Selector, context.temp_allocator)

	matched_any := false

	// Optional tag or '*'
	if p.pos < len(p.src) {
		if p.src[p.pos] == '*' {
			c.tag = "*"
			p.pos += 1
			matched_any = true
		} else if is_css_ident_start(p.src[p.pos]) {
			c.tag = parse_ident(p)
			matched_any = true
		}
	}

	for p.pos < len(p.src) {
		ch := p.src[p.pos]
		switch ch {
		case '#':
			p.pos += 1
			ident := parse_ident(p)
			if len(ident) == 0 {
				return {}, false
			}
			c.id = ident
			matched_any = true
		case '.':
			p.pos += 1
			ident := parse_ident(p)
			if len(ident) == 0 {
				return {}, false
			}
			append(&c.classes, ident)
			matched_any = true
		case '[':
			attr, aok := parse_attr_selector(p)
			if !aok {
				return {}, false
			}
			append(&c.attrs, attr)
			matched_any = true
		case ':':
			p.pos += 1
			if p.pos < len(p.src) && p.src[p.pos] == ':' {
				return {}, false
			}
			name := parse_ident(p)
			switch name {
			case "first-child":
				append(&c.pseudos, Pseudo_Kind.First_Child)
			case "last-child":
				append(&c.pseudos, Pseudo_Kind.Last_Child)
			case "empty":
				append(&c.pseudos, Pseudo_Kind.Empty)
			case "root":
				append(&c.pseudos, Pseudo_Kind.Root)
			case "not":
				if p.pos >= len(p.src) || p.src[p.pos] != '(' {
					return {}, false
				}
				p.pos += 1
				skip_ws(p)
				inner, iok := parse_compound(p)
				if !iok {
					return {}, false
				}
				skip_ws(p)
				if p.pos >= len(p.src) || p.src[p.pos] != ')' {
					return {}, false
				}
				p.pos += 1
				append(&c.negations, inner)
			case:
				return {}, false
			}
			matched_any = true
		case:
			return c, matched_any
		}
	}

	return c, matched_any
}

@(private = "file")
parse_attr_selector :: proc(p: ^Selector_Parser) -> (a: Attr_Matcher, ok: bool) {
	p.pos += 1 // skip '['
	skip_ws(p)
	name := parse_ident(p)
	if len(name) == 0 {
		return {}, false
	}
	a.name = name
	skip_ws(p)
	if p.pos >= len(p.src) {
		return {}, false
	}
	if p.src[p.pos] == ']' {
		p.pos += 1
		a.op = .Exists
		return a, true
	}

	switch p.src[p.pos] {
	case '=':
		a.op = .Equals
		p.pos += 1
	case '~', '|', '^', '$', '*':
		op_ch := p.src[p.pos]
		if p.pos + 1 >= len(p.src) || p.src[p.pos + 1] != '=' {
			return {}, false
		}
		switch op_ch {
		case '~':
			a.op = .Includes
		case '|':
			a.op = .Dash
		case '^':
			a.op = .Prefix
		case '$':
			a.op = .Suffix
		case '*':
			a.op = .Substring
		}
		p.pos += 2
	case:
		return {}, false
	}

	skip_ws(p)
	if p.pos >= len(p.src) {
		return {}, false
	}
	if p.src[p.pos] == '"' || p.src[p.pos] == '\'' {
		q := p.src[p.pos]
		p.pos += 1
		start := p.pos
		for p.pos < len(p.src) && p.src[p.pos] != q {
			p.pos += 1
		}
		if p.pos >= len(p.src) {
			return {}, false
		}
		a.value = p.src[start:p.pos]
		p.pos += 1
	} else {
		val := parse_ident(p)
		if len(val) == 0 {
			return {}, false
		}
		a.value = val
	}

	skip_ws(p)
	if p.pos < len(p.src) && (p.src[p.pos] == 'i' || p.src[p.pos] == 'I') {
		a.case_insensitive = true
		p.pos += 1
		skip_ws(p)
	}
	if p.pos >= len(p.src) || p.src[p.pos] != ']' {
		return {}, false
	}
	p.pos += 1
	return a, true
}

@(private = "file")
skip_ws :: proc(p: ^Selector_Parser) -> bool {
	start := p.pos
	for p.pos < len(p.src) &&
	    (p.src[p.pos] == ' ' ||
			    p.src[p.pos] == '\t' ||
			    p.src[p.pos] == '\n' ||
			    p.src[p.pos] == '\r') {
		p.pos += 1
	}
	return p.pos > start
}

@(private = "file")
is_css_ident_start :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '-'
}

@(private = "file")
is_css_ident_char :: proc(c: u8) -> bool {
	return is_css_ident_start(c) || (c >= '0' && c <= '9')
}

@(private = "file")
parse_ident :: proc(p: ^Selector_Parser) -> string {
	start := p.pos
	for p.pos < len(p.src) && is_css_ident_char(p.src[p.pos]) {
		p.pos += 1
	}
	return p.src[start:p.pos]
}
