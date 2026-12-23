package yoink

import "core:strings"
import "core:unicode/utf8"

// Clean page title by stripping site-name suffixes/prefixes (| Site, - Site, – Site, — Site, / Site, · Site).
// Returns cleaned title and inferred site name when og:site_name was absent.
clean_title_and_site :: proc(
	title: string,
	site_name: string,
) -> (
	cleaned: string,
	detected_site: string,
) {
	t := strings.trim_space(title)
	if len(t) == 0 {
		return "", ""
	}

	@(rodata, static)
	TITLE_SEPS := [?]string{" | ", " / ", " · ", " - ", " – ", " — "}

	if len(site_name) > 0 && !strings.equal_fold(site_name, t) && count_words(site_name) <= 6 {
		if idx, sep_len, ok := find_title_sep(t, TITLE_SEPS[:], last = true); ok {
			seg := strings.trim_space(t[idx + sep_len:])
			if len(seg) > 0 &&
			   (strings.equal_fold(seg, site_name) || contains_fold(site_name, seg)) {
				return strings.trim_space(t[:idx]), site_name
			}
		}
		if idx, sep_len, ok := find_title_sep(t, TITLE_SEPS[:], last = false); ok {
			seg := strings.trim_space(t[:idx])
			if len(seg) > 0 &&
			   (strings.equal_fold(seg, site_name) || contains_fold(site_name, seg)) {
				return strings.trim_space(t[idx + sep_len:]), site_name
			}
		}
	}

	if idx, sep_len, ok := find_title_sep(t, TITLE_SEPS[:3], last = true); ok {
		left, right := strings.trim_space(t[:idx]), strings.trim_space(t[idx + sep_len:])
		if lw, rw := count_words(left), count_words(right);
		   rw >= 1 && rw <= 3 && lw >= 2 && lw >= rw * 2 {
			return left, right
		}
	}
	if idx, sep_len, ok := find_title_sep(t, TITLE_SEPS[:3], last = false); ok {
		left, right := strings.trim_space(t[:idx]), strings.trim_space(t[idx + sep_len:])
		if lw, rw := count_words(left), count_words(right);
		   lw >= 1 && lw <= 3 && rw >= 2 && rw >= lw * 2 {
			return right, left
		}
	}
	if idx, sep_len, ok := find_title_sep(t, TITLE_SEPS[3:], last = true); ok {
		left, right := strings.trim_space(t[:idx]), strings.trim_space(t[idx + sep_len:])
		if lw, rw := count_words(left), count_words(right);
		   rw >= 1 && rw <= 2 && lw >= 2 && lw > rw {
			return left, right
		}
	}

	return t, ""
}

@(private = "file")
find_title_sep :: proc(
	s: string,
	seps: []string,
	last: bool,
) -> (
	idx: int,
	sep_len: int,
	ok: bool,
) {
	best := last ? -1 : len(s)
	best_len := 0
	for sep in seps {
		if last {
			if p := strings.last_index(s, sep); p > best {
				best, best_len = p, len(sep)
			}
		} else if p := strings.index(s, sep); p > 0 && p < best {
			best, best_len = p, len(sep)
		}
	}
	return best, best_len, last ? best > 0 : best < len(s)
}

@(private = "file")
is_cjk_word_rune :: #force_inline proc(r: rune) -> bool {
	return(
		(r >= 0x4E00 && r <= 0x9FFF) ||
		(r >= 0x3400 && r <= 0x4DBF) ||
		(r >= 0x3040 && r <= 0x30FF) ||
		(r >= 0xAC00 && r <= 0xD7AF) ||
		(r >= 0xF900 && r <= 0xFAFF) \
	)
}

@(private = "file")
is_cjk_punct_or_space :: #force_inline proc(r: rune) -> bool {
	return(
		(r >= 0x3000 && r <= 0x303F) ||
		(r >= 0xFF01 && r <= 0xFF0F) ||
		(r >= 0xFF1A && r <= 0xFF20) ||
		r == 0x00A0 \
	)
}

// Count words with CJK/Kana/Hangul support (each CJK ideograph/syllable counts as 1 word,
// whitespace-delimited tokens for Latin/Cyrillic/Arabic/Greek/Devanagari/etc.).
count_words :: proc(s: string) -> int {
	n := 0
	in_word := false
	i := 0
	for i < len(s) {
		b := s[i]
		if b < 0x80 {
			ws := b == ' ' || b == '\t' || b == '\n' || b == '\r'
			if !ws && !in_word {
				n += 1
				in_word = true
			} else if ws {
				in_word = false
			}
			i += 1
			continue
		}
		r, size := utf8.decode_rune_in_string(s[i:])
		if size <= 0 {
			i += 1
			continue
		}
		i += size
		if is_cjk_word_rune(r) {
			n += 1
			in_word = false
		} else if is_cjk_punct_or_space(r) {
			in_word = false
		} else if !in_word {
			n += 1
			in_word = true
		}
	}
	return n
}

has_sentence_punct :: proc(s: string) -> bool {
	i := 0
	for i < len(s) {
		b := s[i]
		if b < 0x80 {
			if b == '.' || b == '!' || b == '?' {
				return true
			}
			i += 1
			continue
		}
		r, size := utf8.decode_rune_in_string(s[i:])
		if size <= 0 {
			i += 1
			continue
		}
		i += size
		switch r {
		case 0x3002, 0xFF01, 0xFF1F, 0x061F, 0x06D4, 0x0964, 0x2026:
			return true
		}
	}
	return false
}

// Zero-alloc bounded text preview into a stack buffer.
// Returns (slice, overflowed): if overflowed is true, element text exceeds len(buf).
@(private = "file")
preview_text :: proc(doc: ^Document, id: Node_ID, buf: []u8) -> (s: string, overflowed: bool) {
	n := 0
	overflowed = preview_text_walk(doc, id, buf, &n)
	return strings.trim_space(string(buf[:n])), overflowed
}

@(private = "file")
preview_text_walk :: proc(doc: ^Document, id: Node_ID, buf: []u8, pos: ^int) -> bool {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		nd := &doc.nodes[ch]
		switch nd.kind {
		case .Text:
			for i in 0 ..< len(nd.tag) {
				if pos^ >= len(buf) {
					return true
				}
				buf[pos^] = nd.tag[i]
				pos^ += 1
			}
		case .Element:
			if nd.tag != "script" && nd.tag != "style" && nd.tag != "svg" {
				if preview_text_walk(doc, ch, buf, pos) {
					return true
				}
			}
		case .Comment, .Document:
		}
		ch = nd.next
	}
	return false
}

// Remove short (< 280 char) date/byline sibling blocks immediately adjacent to <h1>.
remove_h1_metadata_sibling :: proc(doc: ^Document, h1: Node_ID) {
	sib := doc.nodes[h1].next
	checked := 0
	for sib != NO_NODE && checked < 3 {
		next := doc.nodes[sib].next
		if doc.nodes[sib].kind == .Element {
			checked += 1
			if is_short_metadata_block(doc, sib) {
				node_remove(doc, sib)
			} else if is_direct_prose(doc, sib) {
				break
			}
		}
		sib = next
	}
	prev := doc.nodes[h1].prev
	for prev != NO_NODE {
		if doc.nodes[prev].kind == .Element {
			if is_short_metadata_block(doc, prev) {
				node_remove(doc, prev)
			}
			break
		}
		prev = doc.nodes[prev].prev
	}
}

// Single-pass zero-alloc content-pattern cleanup in --article --frontmatter mode.
strip_article_patterns :: proc(doc: ^Document, target: Node_ID, title: string) {
	_ = title
	seen_prose := false
	strip_patterns_pass(doc, target, &seen_prose)
}

@(private = "file")
strip_patterns_pass :: proc(doc: ^Document, root: Node_ID, seen_prose: ^bool) {
	buf: [280]u8
	ch := doc.nodes[root].first_child
	for ch != NO_NODE {
		next := doc.nodes[ch].next
		n := &doc.nodes[ch]
		if n.kind != .Element {
			ch = next
			continue
		}

		tag := n.tag
		// Skip opaque content subtrees immediately
		if tag == "pre" || tag == "code" || tag == "svg" || tag == "math" {
			ch = next
			continue
		}

		// 1. Table of Contents lists & trailing image-card lists
		if tag == "ul" || tag == "ol" {
			if is_toc_list(doc, ch) {
				node_remove(doc, ch)
				ch = next
				continue
			}
			if seen_prose^ && is_trailing_image_card_list(doc, ch) {
				node_remove(doc, ch)
				ch = next
				continue
			}
			strip_patterns_pass(doc, ch, seen_prose)
			ch = next
			continue
		}

		// 2. Two-column layout table sidebar removal (e.g., Blogger 2-col layout)
		if tag == "tr" {
			strip_layout_table_sidebar(doc, ch)
			strip_patterns_pass(doc, ch, seen_prose)
			ch = next
			continue
		}

		// 3a. Standalone "Table of Contents" headings before prose
		if !seen_prose^ && len(tag) == 2 && tag[0] == 'h' && tag[1] >= '2' && tag[1] <= '6' {
			if hdr, ov := preview_text(doc, ch, buf[:40]);
			   !ov && strings.equal_fold(hdr, "table of contents") {
				node_remove(doc, ch)
				ch = next
				continue
			}
		}

		// 3. Trailing Related / CTA headings (direct or inside single-child div.mw-heading wrapper)
		if seen_prose^ {
			hdr_el := NO_NODE
			if len(tag) == 2 && tag[0] == 'h' && tag[1] >= '2' && tag[1] <= '6' {
				hdr_el = ch
			} else if tag == "div" && count_direct_elems_bounded(doc, ch, 2) == 1 {
				hdr_el = find_first_heading_shallow(doc, ch)
			}
			if hdr_el != NO_NODE {
				hdr, ov := preview_text(doc, hdr_el, buf[:80])
				if !ov && strings.equal_fold(strings.trim_space(hdr), "table of contents") {
					node_remove(doc, ch)
					ch = next
					continue
				}
				if !ov && equal_any_fold(strings.trim_space(hdr), "references", "footnotes") {
					if next_el := next_elem_child(doc, next);
					   next_el != NO_NODE && is_footnote_or_refs_section(doc, next_el) {
						node_remove(doc, ch)
						ch = next
						continue
					}
				}
				if !ov &&
				   is_related_or_cta_heading(hdr) &&
				   !has_direct_prose_sibling_after(doc, ch) {
					cur := ch
					for cur != NO_NODE {
						nxt := doc.nodes[cur].next
						if is_footnote_or_refs_section(doc, cur) {
							break
						}
						node_remove(doc, cur)
						cur = nxt
					}
					ch = cur
					continue
				}
				if hdr_el == ch {
					ch = next
					continue
				}
			}
		}

		// 4. Trailing related-post card grids & trailing byline sections after prose
		if seen_prose^ && (tag == "section" || tag == "div") {
			if is_related_card_grid(doc, ch) {
				node_remove(doc, ch)
				ch = next
				continue
			}
			if tag == "section" && is_short_metadata_block(doc, ch) {
				node_remove(doc, ch)
				ch = next
				continue
			}
		}

		// 5. Fast bounded preview for short widget / newsletter / inline related / leading chrome checks
		if tag == "div" ||
		   tag == "section" ||
		   tag == "aside" ||
		   tag == "p" ||
		   tag == "span" ||
		   tag == "a" {
			// Skip <span> unless it has a direct text child or is before prose
			if tag == "span" &&
			   seen_prose^ &&
			   (n.first_child == NO_NODE || doc.nodes[n.first_child].kind != .Text) {
				strip_patterns_pass(doc, ch, seen_prose)
				ch = next
				continue
			}

			// Inline related/CTA container box (check first child heading only)
			if (tag == "div" || tag == "section" || tag == "aside") &&
			   is_inline_related_block(doc, ch, buf[:80]) {
				node_remove(doc, ch)
				ch = next
				continue
			}

			// Leading chrome (before first prose block)
			if !seen_prose^ && is_leading_chrome_node(doc, ch, buf[:]) {
				node_remove(doc, ch)
				ch = next
				continue
			}

			// Standalone "For More on This Topic" intro label + attached Substack embed card
			if seen_prose^ &&
			   (tag == "p" || tag == "div") &&
			   count_direct_elems_bounded(doc, ch, 3) <= 2 {
				hdr, ov := preview_text(doc, ch, buf[:80])
				if !ov &&
				   (has_prefix_fold(hdr, "for more on ") ||
						   has_prefix_fold(hdr, "for more about ")) {
					if next_el := next_elem_child(doc, next); next_el != NO_NODE {
						nbuf: [280]u8
						ntxt, nov := preview_text(doc, next_el, nbuf[:])
						if !nov && contains_fold(ntxt, "read full story") {
							next = doc.nodes[next_el].next
							node_remove(doc, next_el)
							node_remove(doc, ch)
							ch = next
							continue
						}
					}
				}
			}

			// Short social counter / timezone widget / newsletter box (skip big multi-block containers)
			if tag != "a" && count_direct_elems_bounded(doc, ch, 5) <= 4 {
				txt, ov := preview_text(doc, ch, buf[:])
				if !ov && len(txt) > 0 {
					if is_social_or_widget_text(txt) && !has_any_desc_tag(doc, ch, "img", "pre") {
						node_remove(doc, ch)
						ch = next
						continue
					}
					if tag != "span" &&
					   is_newsletter_or_cta_text(txt) &&
					   !has_any_desc_tag(doc, ch, "article", "pre", "table") {
						node_remove(doc, ch)
						ch = next
						continue
					}
				}
			}
		}

		// 6. Track prose (only needed until seen_prose^ flips true!) & recurse
		if !seen_prose^ && is_direct_prose(doc, ch) {
			seen_prose^ = true
		} else {
			strip_patterns_pass(doc, ch, seen_prose)
		}

		ch = next
	}
}

// Strip link-dense (> 75%) sidebar <td> cell in 2-column layout tables (no <th>).
@(private = "file")
strip_layout_table_sidebar :: proc(doc: ^Document, tr: Node_ID) {
	c0 := NO_NODE
	c1 := NO_NODE
	count := 0
	ch := doc.nodes[tr].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			if doc.nodes[ch].tag == "th" {
				return
			}
			if doc.nodes[ch].tag == "td" {
				count += 1
				if count == 1 {
					c0 = ch
				} else if count == 2 {
					c1 = ch
				} else {
					return
				}
			}
		}
		ch = doc.nodes[ch].next
	}
	if count != 2 {
		return
	}
	t0, l0 := count_link_density(doc, c0)
	t1, l1 := count_link_density(doc, c1)
	if t0 >= 200 && l0 * 10 < t0 * 4 && t1 >= 40 && l1 * 10 >= t1 * 5 {
		node_remove(doc, c1)
	} else if t1 >= 200 && l1 * 10 < t1 * 4 && t0 >= 40 && l0 * 10 >= t0 * 5 {
		node_remove(doc, c0)
	}
}

// Detect trailing related-post card grids: a <section>/<div> after prose whose first
// heading is a Related/CTA heading OR whose <article> cards are wrapped inside <a> links.
@(private = "file")
is_related_card_grid :: proc(doc: ^Document, id: Node_ID) -> bool {
	has_related_hdr := false
	linked_articles := 0
	short_articles := 0
	buf: [64]u8
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if !has_related_hdr {
				h :=
					(len(n.tag) == 2 && n.tag[0] == 'h') ? ch : find_first_heading_shallow(doc, ch)
				if h != NO_NODE {
					if hdr, ov := preview_text(doc, h, buf[:]);
					   !ov && is_related_or_cta_heading(hdr) {
						has_related_hdr = true
					}
				}
			}
			art := n.tag == "article" ? ch : find_first_tag(doc, ch, "article")
			if art != NO_NODE {
				if has_at_least_text_bytes(doc, art, 240) {
					return false
				}
				short_articles += 1
				if p := doc.nodes[art].parent; p != NO_NODE && doc.nodes[p].tag == "a" {
					linked_articles += 1
				}
			}
		}
		ch = n.next
	}
	return short_articles >= 2 && (has_related_hdr || linked_articles >= 2)
}

@(private = "file")
find_first_heading_shallow :: proc(doc: ^Document, id: Node_ID) -> Node_ID {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			t := doc.nodes[ch].tag
			if len(t) == 2 && t[0] == 'h' && t[1] >= '2' && t[1] <= '6' {
				return ch
			}
		}
		ch = doc.nodes[ch].next
	}
	return NO_NODE
}

@(private = "file")
is_footnote_or_refs_section :: proc(doc: ^Document, id: Node_ID) -> bool {
	if doc.nodes[id].kind != .Element {
		return false
	}
	if is_footnote_element(doc, id) ||
	   has_class_token(doc, id, "references") ||
	   has_class_token(doc, id, "reflist") {
		return true
	}
	buf: [64]u8
	tag := doc.nodes[id].tag
	if len(tag) == 2 && tag[0] == 'h' && tag[1] >= '2' && tag[1] <= '6' {
		hdr, ov := preview_text(doc, id, buf[:])
		if !ov &&
		   equal_any_fold(
			   hdr,
			   "references",
			   "footnotes",
			   "notes",
			   "citations",
			   "bibliography",
			   "endnotes",
		   ) {
			return true
		}
	}
	if tag == "div" || tag == "section" {
		if h2 := find_first_tag(doc, id, "h2"); h2 != NO_NODE {
			hdr, ov := preview_text(doc, h2, buf[:])
			if !ov &&
			   equal_any_fold(
				   hdr,
				   "references",
				   "footnotes",
				   "notes",
				   "citations",
				   "bibliography",
				   "endnotes",
			   ) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
has_direct_prose_sibling_after :: proc(doc: ^Document, id: Node_ID) -> bool {
	sib := doc.nodes[id].next
	checked := 0
	for sib != NO_NODE && checked < 6 {
		if doc.nodes[sib].kind == .Element {
			checked += 1
			if is_direct_prose(doc, sib) {
				return true
			}
		}
		sib = doc.nodes[sib].next
	}
	return false
}

// Detect trailing <ul>/<ol> where every <li> is a linked image card with no prose.
@(private = "file")
is_trailing_image_card_list :: proc(doc: ^Document, list_id: Node_ID) -> bool {
	if has_direct_prose_sibling_after(doc, list_id) {
		return false
	}
	items := 0
	img_links := 0
	ch := doc.nodes[list_id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element && doc.nodes[ch].tag == "li" {
			items += 1
			if find_first_tag(doc, ch, "img") != NO_NODE &&
			   find_first_tag(doc, ch, "a") != NO_NODE {
				tb, _ := count_link_density(doc, ch)
				if tb == 0 {
					img_links += 1
				}
			}
		}
		ch = doc.nodes[ch].next
	}
	return items >= 2 && img_links == items
}

// Detect Table of Contents lists (>= 3 items where >= 75% are internal #anchor links).
@(private = "file")
is_toc_list :: proc(doc: ^Document, list_id: Node_ID) -> bool {
	if has_class_token(doc, list_id, "references") ||
	   has_class_token(doc, list_id, "footnotes") ||
	   has_class_token(doc, list_id, "ltx_biblist") {
		return false
	}
	if p := doc.nodes[list_id].parent; p != NO_NODE {
		if is_footnote_element(doc, p) ||
		   has_class_token(doc, p, "reflist") ||
		   has_class_token(doc, p, "references") {
			return false
		}
	}
	if li := find_first_tag(doc, list_id, "li"); li != NO_NODE {
		if li_id, ok := elem_attr(doc, li, "id");
		   ok &&
		   (has_prefix_fold(li_id, "fn") ||
				   has_prefix_fold(li_id, "cite_note") ||
				   has_prefix_fold(li_id, "bib.")) {
			return false
		}
	}
	total := 0
	hash_links := 0
	count_toc_items(doc, list_id, &total, &hash_links)
	return total >= 3 && hash_links * 4 >= total * 3
}

@(private = "file")
count_toc_items :: proc(doc: ^Document, id: Node_ID, total: ^int, hash_links: ^int) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element && n.tag == "li" {
			total^ += 1
			if a := find_first_tag(doc, ch, "a"); a != NO_NODE {
				if href, ok := elem_attr(doc, a, "href"); ok {
					h := strings.trim_space(href)
					if strings.has_prefix(h, "#") &&
					   !has_prefix_fold(h, "#fn") &&
					   !has_prefix_fold(h, "#cite_") &&
					   !has_prefix_fold(h, "#bib.") {
						hash_links^ += 1
					}
				}
			}
			sub := n.first_child
			for sub != NO_NODE {
				if doc.nodes[sub].kind == .Element &&
				   (doc.nodes[sub].tag == "ul" || doc.nodes[sub].tag == "ol") {
					count_toc_items(doc, sub, total, hash_links)
				}
				sub = doc.nodes[sub].next
			}
		}
		ch = n.next
	}
}

@(private = "file")
is_social_or_widget_text :: proc(txt: string) -> bool {
	if len(txt) > 90 {
		return false
	}
	if has_prefix_fold(txt, "current time in") {
		return true
	}
	if txt[0] >= '0' && txt[0] <= '9' {
		i := 0
		for i < len(txt) && txt[i] >= '0' && txt[i] <= '9' {
			i += 1
		}
		rest := strings.trim_space(txt[i:])
		@(rodata, static)
		SOCIAL_UNITS := [?]string {
			"like",
			"likes",
			"comment",
			"comments",
			"share",
			"shares",
			"retweet",
			"retweets",
			"repost",
			"reposts",
			"restack",
			"restacks",
		}
		return equal_any_fold_slice(rest, SOCIAL_UNITS[:])
	}
	return false
}

@(private = "file")
count_direct_elems_bounded :: proc(doc: ^Document, id: Node_ID, limit: int) -> int {
	n := 0
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			n += 1
			if n >= limit {
				return n
			}
		}
		ch = doc.nodes[ch].next
	}
	return n
}

@(private = "file")
is_newsletter_or_cta_text :: proc(txt: string) -> bool {
	if contains_fold(txt, "newsletter") ||
	   contains_fold(txt, "email alert") ||
	   contains_fold(txt, "get notified") {
		if contains_fold(txt, "subscribe") ||
		   contains_fold(txt, "sign up") ||
		   contains_fold(txt, "sign-up") {
			return true
		}
	}
	if contains_fold(txt, "ready to block") &&
	   (contains_fold(txt, "get started") || contains_fold(txt, "book a demo")) {
		return true
	}
	return false
}

@(private = "file")
is_inline_related_block :: proc(doc: ^Document, id: Node_ID, buf: []u8) -> bool {
	first_el := next_elem_child(doc, doc.nodes[id].first_child)
	if first_el == NO_NODE {
		return false
	}
	ftag := doc.nodes[first_el].tag
	if ftag != "h2" &&
	   ftag != "h3" &&
	   ftag != "h4" &&
	   ftag != "h5" &&
	   ftag != "p" &&
	   ftag != "div" &&
	   ftag != "span" {
		return false
	}
	hdr, ov := preview_text(doc, first_el, buf)
	if ov || !is_related_or_cta_heading(hdr) {
		return false
	}
	if art := find_first_tag(doc, id, "article");
	   art != NO_NODE && has_at_least_text_bytes(doc, art, 400) {
		return false
	}
	total_bytes, link_bytes := count_link_density(doc, id)
	return total_bytes > 0 && link_bytes * 10 >= total_bytes * 4
}

@(private = "file")
is_leading_chrome_node :: proc(doc: ^Document, id: Node_ID, buf: []u8) -> bool {
	n := &doc.nodes[id]
	if n.tag == "a" {
		if cls, ok := elem_attr(doc, id, "class"); ok {
			if contains_fold(cls, "banner") ||
			   contains_fold(cls, "backlink") ||
			   contains_fold(cls, "back-link") {
				return true
			}
		}
		if typ, ok := elem_attr(doc, id, "type");
		   ok && strings.equal_fold(strings.trim_space(typ), "button") {
			return true
		}
		txt, ov := preview_text(doc, id, buf)
		if !ov &&
		   (contains_fold(txt, "you're invited") ||
				   contains_fold(txt, "you’re invited") ||
				   has_prefix_fold(txt, "←") ||
				   has_prefix_fold(txt, "back to ")) {
			return true
		}
		return false
	}
	if n.tag == "div" || n.tag == "span" {
		txt, ov := preview_text(doc, id, buf)
		if ov {
			return false
		}
		if has_any_desc_tag(doc, id, "h1", "h2", "img", "article", "p") {
			return false
		}
		if cls, ok := elem_attr(doc, id, "class"); ok {
			if contains_fold(cls, "badge") || contains_fold(cls, "eyebrow") {
				return true
			}
		}
		if has_prefix_fold(txt, "←") ||
		   has_prefix_fold(txt, "back to ") ||
		   has_prefix_fold(txt, "posted by ") {
			return true
		}
	}
	return false
}

@(private = "file")
is_related_or_cta_heading :: proc(hdr: string) -> bool {
	t := strings.trim_space(hdr)
	if len(t) == 0 || len(t) > 50 {
		return false
	}
	t = strings.trim_right(t, ": ")
	@(rodata, static)
	RELATED_HEADINGS := [?]string {
		"related posts",
		"related articles",
		"related stories",
		"related content",
		"related reads",
		"related reading",
		"read next",
		"read more",
		"read also",
		"continue reading",
		"keep reading",
		"further reading",
		"see also",
		"more to read",
		"more to explore",
		"explore more",
		"about the author",
		"latest news",
		"latest posts",
		"latest articles",
		"best accessories",
		"comments",
		"subscribe",
		"sign up",
		"follow us",
		"share this",
		"stay updated",
		"stay connected",
		"next steps",
		"関連記事",
		"おすすめ記事",
		"相关阅读",
		"相关文章",
		"推荐阅读",
		"articles similaires",
		"lire aussi",
		"ähnliche artikel",
		"weiterlesen",
		"artículos relacionados",
		"leer más",
		"похожие статьи",
		"читайте также",
	}
	return(
		equal_any_fold_slice(t, RELATED_HEADINGS[:]) ||
		has_prefix_fold(t, "more from ") ||
		has_prefix_fold(t, "for more on ") ||
		has_prefix_fold(t, "for more about ") ||
		has_prefix_fold(t, "you might also") ||
		has_prefix_fold(t, "you may also") \
	)
}

@(private = "file")
has_any_desc_tag :: proc(doc: ^Document, id: Node_ID, tags: ..string) -> bool {
	for ch := doc.nodes[id].first_child; ch != NO_NODE; ch = doc.nodes[ch].next {
		if doc.nodes[ch].kind != .Element {
			continue
		}
		for t in tags {
			if doc.nodes[ch].tag == t {
				return true
			}
		}
		if has_any_desc_tag(doc, ch, ..tags) {
			return true
		}
	}
	return false
}

@(private = "file")
is_short_metadata_block :: proc(doc: ^Document, id: Node_ID) -> bool {
	if has_any_desc_tag(doc, id, "pre", "table") {
		return false
	}
	buf: [280]u8
	txt, ov := preview_text(doc, id, buf[:])
	if ov || len(txt) == 0 {
		return false
	}
	if has_prefix_fold(txt, "date:") ||
	   has_prefix_fold(txt, "from:") ||
	   has_prefix_fold(txt, "to:") ||
	   has_prefix_fold(txt, "subject:") {
		return false
	}
	words := count_words(txt)
	if words > 35 {
		return false
	}
	if has_prefix_fold(txt, "by ") ||
	   has_prefix_fold(txt, "posted by ") ||
	   has_prefix_fold(txt, "written by ") {
		if words >= 12 || (words > 4 && strings.has_suffix(txt, ".")) {
			return false
		}
		return true
	}
	if has_date_text(txt) || find_first_tag(doc, id, "time") != NO_NODE {
		if words >= 18 && has_sentence_punct(txt) {
			return false
		}
		return true
	}
	return false
}

@(private = "file")
has_date_text :: proc(s: string) -> bool {
	@(rodata, static)
	MONTHS := [?]string {
		"january ",
		"february ",
		"march ",
		"april ",
		"may ",
		"june ",
		"july ",
		"august ",
		"september ",
		"october ",
		"november ",
		"december ",
		"jan ",
		"feb ",
		"mar ",
		"apr ",
		"jun ",
		"jul ",
		"aug ",
		"sep ",
		"oct ",
		"nov ",
		"dec ",
	}
	for m in MONTHS {
		if contains_fold(s, m) {
			return true
		}
	}
	for i := 0; i + 6 < len(s); i += 1 {
		if (s[i] == '1' || s[i] == '2') &&
		   s[i + 1] >= '0' &&
		   s[i + 1] <= '9' &&
		   s[i + 2] >= '0' &&
		   s[i + 2] <= '9' &&
		   s[i + 3] >= '0' &&
		   s[i + 3] <= '9' {
			if i + 9 < len(s) &&
			   (s[i + 4] == '-' || s[i + 4] == '/') &&
			   s[i + 5] >= '0' &&
			   s[i + 5] <= '9' {
				return true
			}
			// CJK year marker "年" (E5 B9 B4)
			if s[i + 4] == 0xE5 && s[i + 5] == 0xB9 && s[i + 6] == 0xB4 {
				return true
			}
		}
	}
	return false
}

@(private = "file")
is_direct_prose :: proc(doc: ^Document, id: Node_ID) -> bool {
	tag := doc.nodes[id].tag
	if tag != "p" && tag != "blockquote" && tag != "li" {
		if tag != "span" {
			return false
		}
		as_val, ok := elem_attr(doc, id, "data-as")
		if !ok || as_val != "p" {
			return false
		}
	}
	buf: [200]u8
	txt, ov := preview_text(doc, id, buf[:])
	if !ov && (len(txt) < 48 || !has_sentence_punct(txt)) {
		return false
	}
	if count_words(txt) < 10 {
		return false
	}
	tb, lb := count_link_density(doc, id)
	return tb > 0 && lb * 10 <= tb * 7
}
