package yoink

import "core:fmt"
import "core:net"
import "core:strings"

Struct_Meta :: struct {
	title:     string,
	author:    string,
	site:      string,
	published: string,
	url:       string,
}

@(private = "file")
Comment_Item :: struct {
	author: string,
	date:   string,
	url:    string,
	score:  string,
	body:   string,
	depth:  int,
}

// Fast single-pass detection of structured social/thread/forum/email/listing DOMs.
// Emits unified Markdown (post + --- + ## Comments + nested > **author** · [date](url) · score).
extract_structured_md :: proc(
	doc: ^Document,
	root: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	// Quick O(n) single-pass probe for structured site markers
	markers := Site_Markers {
		hn_main            = NO_NODE,
		hn_fatitem         = NO_NODE,
		hn_comments        = NO_NODE,
		hn_listing_row     = NO_NODE,
		reddit_link        = NO_NODE,
		reddit_comments    = NO_NODE,
		gmail_row          = NO_NODE,
		first_tweet        = NO_NODE,
		x_2026_avatar      = NO_NODE,
		mastodon_main      = NO_NODE,
		gh_discussion      = NO_NODE,
		substack_permalink = NO_NODE,
		substack_note      = NO_NODE,
	}
	probe_site_markers(doc, root, &markers)

	if markers.hn_main != NO_NODE {
		if markers.hn_fatitem != NO_NODE {
			return extract_hn_item(
				doc,
				markers.hn_fatitem,
				markers.hn_comments,
				base_url,
				allocator,
			)
		}
		if markers.hn_listing_row != NO_NODE {
			return extract_hn_listing(doc, markers.hn_main, base_url, allocator)
		}
	}
	if markers.reddit_link != NO_NODE && markers.reddit_comments != NO_NODE {
		return extract_old_reddit(
			doc,
			markers.reddit_link,
			markers.reddit_comments,
			base_url,
			allocator,
		)
	}
	if markers.gmail_row != NO_NODE {
		return extract_gmail_thread(doc, root, base_url, allocator)
	}
	if markers.first_tweet != NO_NODE {
		return extract_x_tweets(doc, root, base_url, allocator)
	}
	if markers.x_2026_avatar != NO_NODE {
		return extract_x_2026_thread(doc, root, base_url, allocator)
	}
	if markers.mastodon_main != NO_NODE {
		return extract_mastodon_thread(doc, root, markers.mastodon_main, base_url, allocator)
	}
	if markers.gh_discussion != NO_NODE {
		return extract_github_pr(doc, markers.gh_discussion, base_url, allocator)
	}
	if markers.substack_note != NO_NODE {
		return extract_substack_note(
			doc,
			root,
			markers.substack_permalink,
			markers.substack_note,
			base_url,
			allocator,
		)
	}
	return "", {}
}

@(private = "file")
Site_Markers :: struct {
	hn_main:            Node_ID,
	hn_fatitem:         Node_ID,
	hn_comments:        Node_ID,
	hn_listing_row:     Node_ID,
	reddit_link:        Node_ID,
	reddit_comments:    Node_ID,
	gmail_row:          Node_ID,
	first_tweet:        Node_ID,
	x_2026_avatar:      Node_ID,
	mastodon_main:      Node_ID,
	gh_discussion:      Node_ID,
	substack_permalink: Node_ID,
	substack_note:      Node_ID,
}

@(private = "file")
probe_site_markers :: proc(doc: ^Document, id: Node_ID, m: ^Site_Markers) {
	if id == NO_NODE {
		return
	}
	n := &doc.nodes[id]
	if n.kind == .Element && n.attr_count > 0 {
		for a in doc.attrs[n.attr_start:n.attr_start + n.attr_count] {
			switch a.name {
			case "id":
				if m.hn_main == NO_NODE && a.value == "hnmain" {
					m.hn_main = id
				}
			case "data-testid":
				if m.first_tweet == NO_NODE && n.tag == "article" && a.value == "tweet" {
					m.first_tweet = id
				}
			case "data-post-avatar":
				if m.x_2026_avatar == NO_NODE && a.value == "true" {
					m.x_2026_avatar = id
				}
			case "class":
				if m.hn_fatitem == NO_NODE &&
				   n.tag == "table" &&
				   has_whitespace_token(a.value, "fatitem") {
					m.hn_fatitem = id
				}
				if m.hn_comments == NO_NODE &&
				   n.tag == "table" &&
				   has_whitespace_token(a.value, "comment-tree") {
					m.hn_comments = id
				}
				if m.hn_listing_row == NO_NODE &&
				   n.tag == "tr" &&
				   has_whitespace_token(a.value, "athing") {
					m.hn_listing_row = id
				}
				if m.reddit_link == NO_NODE &&
				   n.tag == "div" &&
				   has_whitespace_token(a.value, "thing") &&
				   has_whitespace_token(a.value, "link") {
					m.reddit_link = id
				}
				if m.reddit_comments == NO_NODE &&
				   n.tag == "div" &&
				   has_whitespace_token(a.value, "commentarea") {
					m.reddit_comments = id
				}
				if m.gmail_row == NO_NODE &&
				   n.tag == "div" &&
				   has_whitespace_token(a.value, "adn") &&
				   has_whitespace_token(a.value, "ads") {
					m.gmail_row = id
				}
				if m.mastodon_main == NO_NODE &&
				   n.tag == "div" &&
				   has_whitespace_token(a.value, "detailed-status") {
					m.mastodon_main = id
				}
				if m.gh_discussion == NO_NODE &&
				   n.tag == "div" &&
				   has_whitespace_token(a.value, "js-discussion") {
					m.gh_discussion = id
				}
				if m.substack_permalink == NO_NODE && contains_fold(a.value, "feedPermalinkUnit") {
					m.substack_permalink = id
				}
				if m.substack_note == NO_NODE && has_whitespace_token(a.value, "FeedProseMirror") {
					m.substack_note = id
				}
			}
		}
	}
	if n.tag == "pre" || n.tag == "code" || n.tag == "svg" || n.tag == "math" {
		return
	}
	for ch := n.first_child; ch != NO_NODE; ch = doc.nodes[ch].next {
		probe_site_markers(doc, ch, m)
	}
}

@(private = "file")
node_text_trimmed :: #force_inline proc(doc: ^Document, id: Node_ID) -> string {
	return strings.trim_space(collect_raw_text(doc, id, true, context.temp_allocator))
}

@(private = "file")
node_md_trimmed :: #force_inline proc(doc: ^Document, id: Node_ID, base_url: string) -> string {
	return strings.trim_space(node_to_markdown(doc, id, base_url, true, context.temp_allocator))
}

@(private = "file")
format_author_handle :: proc(name: string, handle: string) -> string {
	if len(name) > 0 && len(handle) > 0 {
		return fmt.tprintf("%s %s", name, handle)
	}
	return len(name) > 0 ? name : handle
}

@(private = "file")
write_comments_section :: proc(b: ^strings.Builder, comments: []Comment_Item, with_heading: bool) {
	if len(comments) == 0 {
		return
	}
	if with_heading {
		if strings.builder_len(b^) > 0 {
			strings.write_string(b, "\n\n---\n\n")
		}
		strings.write_string(b, "## Comments\n\n")
	}
	for c, idx in comments {
		if idx > 0 {
			if c.depth == 0 {
				strings.write_string(b, "\n\n")
			} else {
				strings.write_byte(b, '\n')
				write_quote_prefix(b, c.depth)
				strings.write_byte(b, '\n')
			}
		}
		q := c.depth + 1
		write_quote_prefix(b, q)
		strings.write_string(b, "**")
		strings.write_string(b, c.author)
		strings.write_string(b, "**")
		if len(c.date) > 0 {
			strings.write_string(b, " · ")
			if len(c.url) > 0 {
				strings.write_byte(b, '[')
				strings.write_string(b, c.date)
				strings.write_string(b, "](")
				strings.write_string(b, c.url)
				strings.write_byte(b, ')')
			} else {
				strings.write_string(b, c.date)
			}
		}
		if len(c.score) > 0 {
			strings.write_string(b, " · ")
			strings.write_string(b, c.score)
		}
		if len(c.body) > 0 {
			strings.write_byte(b, '\n')
			write_quote_prefix(b, q)
			it := c.body
			for line in strings.split_lines_iterator(&it) {
				strings.write_byte(b, '\n')
				write_quote_prefix(b, q)
				strings.write_string(b, line)
			}
		}
	}
}

@(private = "file")
write_quote_prefix :: proc(b: ^strings.Builder, depth: int) {
	for _ in 0 ..< depth {
		strings.write_string(b, "> ")
	}
}

@(private = "file")
iso_date_prefix :: proc(raw: string) -> string {
	s := strings.trim_space(raw)
	if len(s) >= 10 && s[4] == '-' && s[7] == '-' {
		return s[:10]
	}
	return s
}

// --- 1. Hacker News (Item + Comments, and Front Page Listing) ---

@(private = "file")
extract_hn_item :: proc(
	doc: ^Document,
	fatitem: Node_ID,
	comment_tree: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	meta := Struct_Meta {
		site = "Hacker News",
		url  = base_url,
	}
	post_url := ""
	post_body := ""

	if titleline := find_desc_class(doc, fatitem, "titleline"); titleline != NO_NODE {
		if a := find_first_tag(doc, titleline, "a"); a != NO_NODE {
			meta.title = node_text_trimmed(doc, a)
			if href, ok := elem_attr(doc, a, "href"); ok {
				h := strings.trim_space(href)
				if has_prefix_fold(h, "http://") || has_prefix_fold(h, "https://") {
					post_url = h
				}
			}
		}
	}
	if subtext := find_desc_class(doc, fatitem, "subtext"); subtext != NO_NODE {
		if u := find_desc_href_prefix(doc, subtext, "user?id="); u != NO_NODE {
			meta.author = node_text_trimmed(doc, u)
		}
		if age := find_desc_class(doc, subtext, "age"); age != NO_NODE {
			if dt, ok := elem_attr(doc, age, "title"); ok {
				meta.published = iso_date_prefix(dt)
			}
		}
	}
	if toptext := find_desc_class(doc, fatitem, "toptext"); toptext != NO_NODE {
		post_body = node_md_trimmed(doc, toptext, base_url)
	}
	if len(post_body) == 0 {
		if comm := find_desc_class(doc, fatitem, "commtext"); comm != NO_NODE {
			// Single-comment permalink page
			if u := find_desc_href_prefix(doc, fatitem, "user?id="); u != NO_NODE {
				meta.author = node_text_trimmed(doc, u)
			}
			if age := find_desc_class(doc, fatitem, "age"); age != NO_NODE {
				if dt, ok := elem_attr(doc, age, "title"); ok {
					meta.published = iso_date_prefix(dt)
				}
			}
			if len(meta.title) == 0 && len(meta.author) > 0 {
				meta.title = fmt.tprintf("Comment by %s on Hacker News", meta.author)
			}
			comm_md := node_md_trimmed(doc, comm, base_url)
			if len(meta.author) > 0 && len(meta.published) > 0 {
				post_body = fmt.tprintf("**%s** · %s\n\n%s", meta.author, meta.published, comm_md)
			} else {
				post_body = comm_md
			}
		}
	}

	comments := make([dynamic]Comment_Item, context.temp_allocator)
	if comment_tree != NO_NODE {
		collect_hn_comments(doc, comment_tree, base_url, &comments)
	}

	b := strings.builder_make(0, 2048, allocator)
	if len(post_url) > 0 {
		strings.write_byte(&b, '[')
		strings.write_string(&b, post_url)
		strings.write_string(&b, "](")
		strings.write_string(&b, post_url)
		strings.write_byte(&b, ')')
	}
	if len(post_body) > 0 {
		if len(post_url) > 0 {
			strings.write_string(&b, "\n\n")
		}
		strings.write_string(&b, post_body)
	}
	write_comments_section(&b, comments[:], true)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
collect_hn_comments :: proc(
	doc: ^Document,
	id: Node_ID,
	base_url: string,
	out: ^[dynamic]Comment_Item,
) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "tr" && has_class_token(doc, ch, "comtr") {
				item_id, _ := elem_attr(doc, ch, "id")
				depth := 0
				if ind := find_desc_class(doc, ch, "ind"); ind != NO_NODE {
					if img := find_first_tag(doc, ind, "img"); img != NO_NODE {
						if w_str, ok := elem_attr(doc, img, "width"); ok {
							depth = parse_ascii_int(w_str) / 40
						}
					} else if indent_attr, ok := elem_attr(doc, ind, "indent"); ok {
						depth = parse_ascii_int(indent_attr)
					}
				}
				author := ""
				date := ""
				score := ""
				if chd := find_desc_class(doc, ch, "comhead"); chd != NO_NODE {
					if u := find_desc_href_prefix(doc, chd, "user?id="); u != NO_NODE {
						author = node_text_trimmed(doc, u)
					}
					if age := find_desc_class(doc, chd, "age"); age != NO_NODE {
						if dt, ok := elem_attr(doc, age, "title"); ok {
							date = iso_date_prefix(dt)
						} else {
							date = node_text_trimmed(doc, age)
						}
					}
					if sc := find_desc_class(doc, chd, "score"); sc != NO_NODE {
						score = node_text_trimmed(doc, sc)
					}
				}
				body := ""
				if comm := find_desc_class(doc, ch, "commtext"); comm != NO_NODE {
					if rep := find_desc_class(doc, comm, "reply"); rep != NO_NODE {
						node_remove(doc, rep)
					}
					body = node_md_trimmed(doc, comm, base_url)
				}
				if len(body) > 0 {
					c_url :=
						len(item_id) > 0 ? fmt.tprintf("https://news.ycombinator.com/item?id=%s", item_id) : ""
					append(
						out,
						Comment_Item {
							author = len(author) > 0 ? author : "unknown",
							date = date,
							url = c_url,
							score = score,
							body = body,
							depth = depth,
						},
					)
				}
			} else {
				collect_hn_comments(doc, ch, base_url, out)
			}
		}
		ch = n.next
	}
}

@(private = "file")
extract_hn_listing :: proc(
	doc: ^Document,
	hnmain: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	b := strings.builder_make(0, 2048, allocator)
	idx := 0
	collect_hn_listing_rows(doc, hnmain, &b, &idx)
	if idx == 0 {
		strings.builder_destroy(&b)
		return "", {}
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(
		b,
	), Struct_Meta{title = "Hacker News", site = "Hacker News", url = base_url}
}

@(private = "file")
collect_hn_listing_rows :: proc(doc: ^Document, id: Node_ID, b: ^strings.Builder, idx: ^int) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "tr" && has_class_token(doc, ch, "athing") {
				titleline := find_desc_class(doc, ch, "titleline")
				if titleline != NO_NODE {
					if a := find_first_tag(doc, titleline, "a"); a != NO_NODE {
						title := node_text_trimmed(doc, a)
						href, _ := elem_attr(doc, a, "href")
						href = strings.trim_space(href)
						if !has_prefix_fold(href, "http://") &&
						   !has_prefix_fold(href, "https://") {
							href = fmt.tprintf(
								"https://news.ycombinator.com/%s",
								strings.trim_left(href, "/"),
							)
						}
						sitestr := ""
						if ss := find_desc_class(doc, titleline, "sitestr"); ss != NO_NODE {
							sitestr = node_text_trimmed(doc, ss)
						}
						item_id, _ := elem_attr(doc, ch, "id")
						score := ""
						author := ""
						comments_txt := ""
						sub_tr := next_elem_child(doc, n.next)
						if sub_tr != NO_NODE && doc.nodes[sub_tr].tag == "tr" {
							if sc := find_desc_class(doc, sub_tr, "score"); sc != NO_NODE {
								score = node_text_trimmed(doc, sc)
							}
							if u := find_desc_href_prefix(doc, sub_tr, "user?id="); u != NO_NODE {
								author = node_text_trimmed(doc, u)
							}
							comments_txt = find_hn_comments_count(doc, sub_tr)
						}
						idx^ += 1
						if idx^ > 1 {
							strings.write_byte(b, '\n')
						}
						fmt.sbprintf(b, "%d. [%s](%s)", idx^, title, href)
						if len(sitestr) > 0 {
							fmt.sbprintf(b, " (%s)", sitestr)
						}
						if len(score) > 0 || len(author) > 0 || len(comments_txt) > 0 {
							strings.write_string(b, "  \n\t")
							wrote := false
							if len(score) > 0 {
								strings.write_string(b, score)
								wrote = true
							}
							if len(author) > 0 {
								if wrote {
									strings.write_string(b, " · ")
								}
								strings.write_string(b, "by ")
								strings.write_string(b, author)
								wrote = true
							}
							if len(comments_txt) > 0 && len(item_id) > 0 {
								if wrote {
									strings.write_string(b, " · ")
								}
								fmt.sbprintf(
									b,
									"[%s](https://news.ycombinator.com/item?id=%s)",
									comments_txt,
									item_id,
								)
							}
						}
					}
				}
			} else {
				collect_hn_listing_rows(doc, ch, b, idx)
			}
		}
		ch = n.next
	}
}

@(private = "file")
find_hn_comments_count :: proc(doc: ^Document, id: Node_ID) -> string {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "a" {
				txt := node_text_trimmed(doc, ch)
				if contains_fold(txt, "comment") || strings.equal_fold(txt, "discuss") {
					// Normalize nbsp to space
					clean, _ := strings.replace_all(txt, "\u00a0", " ", context.temp_allocator)
					return clean
				}
			} else if found := find_hn_comments_count(doc, ch); len(found) > 0 {
				return found
			}
		}
		ch = n.next
	}
	return ""
}

// --- 2. Old Reddit ---

@(private = "file")
extract_old_reddit :: proc(
	doc: ^Document,
	link_div: Node_ID,
	comment_area: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	meta := Struct_Meta {
		url = base_url,
	}
	if a := find_desc_class(doc, link_div, "title"); a != NO_NODE {
		meta.title = node_text_trimmed(doc, a)
	}
	if author, ok := elem_attr(doc, link_div, "data-author"); ok {
		meta.author = strings.trim_space(author)
	}
	if sub, ok := elem_attr(doc, link_div, "data-subreddit");
	   ok && len(strings.trim_space(sub)) > 0 {
		meta.site = fmt.tprintf("r/%s", strings.trim_space(sub))
	} else {
		meta.site = "Reddit"
	}
	if tm := find_first_tag(doc, link_div, "time"); tm != NO_NODE {
		if dt, ok := elem_attr(doc, tm, "datetime"); ok {
			meta.published = strings.trim_space(dt)
		}
	}

	post_body := ""
	if md_div := find_desc_class(doc, link_div, "md"); md_div != NO_NODE {
		post_body = node_md_trimmed(doc, md_div, base_url)
	}

	comments := make([dynamic]Comment_Item, context.temp_allocator)
	collect_old_reddit_comments(doc, comment_area, base_url, 0, &comments)
	if len(meta.published) == 0 && len(comments) > 0 {
		if tm := find_first_tag(doc, comment_area, "time"); tm != NO_NODE {
			if dt, ok := elem_attr(doc, tm, "datetime"); ok {
				meta.published = strings.trim_space(dt)
			}
		}
	}

	b := strings.builder_make(0, 2048, allocator)
	if len(post_body) > 0 {
		strings.write_string(&b, post_body)
	}
	write_comments_section(&b, comments[:], true)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
collect_old_reddit_comments :: proc(
	doc: ^Document,
	id: Node_ID,
	base_url: string,
	depth: int,
	out: ^[dynamic]Comment_Item,
) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "div" &&
			   has_class_token(doc, ch, "thing") &&
			   has_class_token(doc, ch, "comment") {
				author, _ := elem_attr(doc, ch, "data-author")
				permalink, _ := elem_attr(doc, ch, "data-permalink")
				entry := find_direct_child_class(doc, ch, "entry")
				date := ""
				score := ""
				body := ""
				if entry != NO_NODE {
					if tm := find_first_tag(doc, entry, "time"); tm != NO_NODE {
						if dt, ok := elem_attr(doc, tm, "datetime"); ok {
							date = iso_date_prefix(dt)
						}
					}
					if sc := find_desc_class(doc, entry, "score"); sc != NO_NODE {
						score = node_text_trimmed(doc, sc)
					}
					if utb := find_desc_class(doc, entry, "usertext-body"); utb != NO_NODE {
						if md := find_desc_class(doc, utb, "md"); md != NO_NODE {
							body = node_md_trimmed(doc, md, base_url)
						}
					}
				}
				if len(body) > 0 {
					c_url := ""
					if len(permalink) > 0 {
						c_url =
							strings.has_prefix(permalink, "http") ? permalink : fmt.tprintf("https://reddit.com%s", permalink)
					}
					append(
						out,
						Comment_Item {
							author = len(author) > 0 ? author : "unknown",
							date = date,
							url = c_url,
							score = score,
							body = body,
							depth = depth,
						},
					)
				}
				if child_div := find_direct_child_class(doc, ch, "child"); child_div != NO_NODE {
					collect_old_reddit_comments(doc, child_div, base_url, depth + 1, out)
				}
			} else {
				collect_old_reddit_comments(doc, ch, base_url, depth, out)
			}
		}
		ch = n.next
	}
}

// --- 3. Gmail Thread ---

@(private = "file")
extract_gmail_thread :: proc(
	doc: ^Document,
	root: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	meta := Struct_Meta {
		site = "Gmail",
		url  = base_url,
	}
	if hp := find_desc_class(doc, root, "hP"); hp != NO_NODE {
		meta.title = node_text_trimmed(doc, hp)
	}
	msgs := make([dynamic]Comment_Item, context.temp_allocator)
	collect_gmail_messages(doc, root, base_url, &msgs)
	if len(msgs) == 0 {
		return "", {}
	}
	meta.author = msgs[0].author

	b := strings.builder_make(0, 2048, allocator)
	write_comments_section(&b, msgs[:], false)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
collect_gmail_messages :: proc(
	doc: ^Document,
	id: Node_ID,
	base_url: string,
	out: ^[dynamic]Comment_Item,
) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "div" &&
			   has_class_token(doc, ch, "adn") &&
			   has_class_token(doc, ch, "ads") {
				author := "Unknown"
				if gd := find_desc_class(doc, ch, "gD"); gd != NO_NODE {
					if nm, ok := elem_attr(doc, gd, "name");
					   ok && len(strings.trim_space(nm)) > 0 {
						author = strings.trim_space(nm)
					} else if txt := node_text_trimmed(doc, gd); len(txt) > 0 {
						author = txt
					}
				}
				date := ""
				if g3 := find_desc_class(doc, ch, "g3"); g3 != NO_NODE {
					if t, ok := elem_attr(doc, g3, "title"); ok && len(strings.trim_space(t)) > 0 {
						date = strings.trim_space(t)
					} else {
						date = node_text_trimmed(doc, g3)
					}
				}
				body := ""
				if a3s := find_desc_class(doc, ch, "a3s"); a3s != NO_NODE {
					strip_article_chrome(doc, a3s)
					strip_gmail_quotes(doc, a3s)
					body = node_md_trimmed(doc, a3s, base_url)
				}
				if len(body) > 0 {
					append(out, Comment_Item{author = author, date = date, body = body, depth = 0})
				}
			} else {
				collect_gmail_messages(doc, ch, base_url, out)
			}
		}
		ch = n.next
	}
}

@(private = "file")
strip_gmail_quotes :: proc(doc: ^Document, id: Node_ID) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		next := doc.nodes[ch].next
		n := &doc.nodes[ch]
		if n.kind == .Element {
			drop := false
			if n.tag == "blockquote" {
				if t, ok := elem_attr(doc, ch, "type"); ok && strings.equal_fold(t, "cite") {
					drop = true
				} else if st, ok2 := elem_attr(doc, ch, "style");
				   ok2 && contains_fold(st, "border-left") {
					drop = true
				}
			} else if has_class_token(doc, ch, "moz-cite-prefix") ||
			   has_class_token(doc, ch, "yahoo_quoted") {
				drop = true
			}
			if drop {
				node_remove(doc, ch)
			} else {
				strip_gmail_quotes(doc, ch)
			}
		}
		ch = next
	}
}

// --- 4. X / Twitter Tweets ---

@(private = "file")
extract_x_tweets :: proc(
	doc: ^Document,
	root: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	tweets := make([dynamic]Node_ID, context.temp_allocator)
	collect_tweets(doc, root, &tweets)
	if len(tweets) == 0 {
		return "", {}
	}
	// If this is an X Article (has long-form twitterArticleRichTextView), fall back to normal extractor
	if find_by_attr(doc, root, "data-testid", "twitterArticleRichTextView") != NO_NODE {
		return "", {}
	}

	main_idx := 0
	// Prefer tweet whose status link matches base_url
	if pos := strings.index(base_url, "/status/"); pos >= 0 {
		status_tail := base_url[pos:]
		for tw, i in tweets {
			if tweet_has_status_href(doc, tw, status_tail) {
				main_idx = i
				break
			}
		}
	}

	main_author, main_handle, main_dt, _ := parse_tweet_meta(doc, tweets[main_idx])
	_ = main_author
	meta := Struct_Meta {
		title     = len(main_handle) > 0 ? fmt.tprintf("Post by %s on X", main_handle) : "Post on X",
		author    = main_handle,
		site      = "X (Twitter)",
		published = main_dt,
		url       = base_url,
	}

	main_body := extract_tweet_body(doc, tweets[main_idx], base_url)
	comments := make([dynamic]Comment_Item, context.temp_allocator)
	for tw, i in tweets {
		if i == main_idx {
			continue
		}
		disp, handle, dt, t_url := parse_tweet_meta(doc, tw)
		t_body := extract_tweet_body(doc, tw, base_url)
		if len(t_body) == 0 {
			continue
		}
		full_author :=
			len(disp) > 0 && len(handle) > 0 ? fmt.tprintf("%s %s", disp, handle) : (len(handle) > 0 ? handle : disp)
		if len(t_url) > 0 && strings.has_prefix(t_url, "/") {
			t_url = fmt.tprintf("https://x.com%s", t_url)
		}
		append(
			&comments,
			Comment_Item {
				author = full_author,
				date = iso_date_prefix(dt),
				url = t_url,
				body = t_body,
				depth = 0,
			},
		)
	}

	b := strings.builder_make(0, 2048, allocator)
	strings.write_string(&b, main_body)
	write_comments_section(&b, comments[:], true)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
collect_tweets :: proc(doc: ^Document, id: Node_ID, out: ^[dynamic]Node_ID) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "article" {
				if tid, ok := elem_attr(doc, ch, "data-testid"); ok && tid == "tweet" {
					append(out, ch)
					ch = n.next
					continue
				}
			}
			collect_tweets(doc, ch, out)
		}
		ch = n.next
	}
}

@(private = "file")
tweet_has_status_href :: proc(doc: ^Document, id: Node_ID, tail: string) -> bool {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "a" {
				if href, ok := elem_attr(doc, ch, "href"); ok && strings.contains(href, tail) {
					return true
				}
			}
			if tweet_has_status_href(doc, ch, tail) {
				return true
			}
		}
		ch = n.next
	}
	return false
}

@(private = "file")
parse_tweet_meta :: proc(
	doc: ^Document,
	tw: Node_ID,
) -> (
	disp: string,
	handle: string,
	dt: string,
	status_url: string,
) {
	if un := find_by_attr(doc, tw, "data-testid", "User-Name"); un != NO_NODE {
		ch := doc.nodes[un].first_child
		for ch != NO_NODE {
			if doc.nodes[ch].kind == .Element {
				txt := node_text_trimmed(doc, ch)
				if strings.has_prefix(txt, "@") {
					handle = txt
				} else if len(disp) == 0 && len(txt) > 0 && txt != "·" {
					disp = txt
				}
			}
			ch = doc.nodes[ch].next
		}
	}
	if tm := find_first_tag(doc, tw, "time"); tm != NO_NODE {
		if d, ok := elem_attr(doc, tm, "datetime"); ok {
			dt = strings.trim_space(d)
		}
		if p := doc.nodes[tm].parent; p != NO_NODE && doc.nodes[p].tag == "a" {
			if href, ok := elem_attr(doc, p, "href"); ok {
				status_url = strings.trim_space(href)
			}
		}
	}
	return disp, handle, dt, status_url
}

@(private = "file")
extract_tweet_body :: proc(doc: ^Document, tw: Node_ID, base_url: string) -> string {
	b := strings.builder_make(0, 256, context.temp_allocator)
	if tt := find_by_attr(doc, tw, "data-testid", "tweetText"); tt != NO_NODE {
		strings.write_string(&b, node_md_trimmed(doc, tt, base_url))
	}
	if photo := find_by_attr(doc, tw, "data-testid", "tweetPhoto"); photo != NO_NODE {
		if img := find_first_tag(doc, photo, "img"); img != NO_NODE {
			src := resolve_image_src(doc, img)
			if len(src) > 0 {
				if strings.builder_len(b) > 0 {
					strings.write_string(&b, "\n\n")
				}
				alt, _ := elem_attr(doc, img, "alt")
				fmt.sbprintf(
					&b,
					"![%s](%s)",
					strings.trim_space(alt),
					resolve_url(base_url, src, context.temp_allocator),
				)
			}
		}
	}
	return strings.to_string(b)
}

// --- 5. Mastodon Thread ---

@(private = "file")
extract_mastodon_thread :: proc(
	doc: ^Document,
	root: Node_ID,
	main_status: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	main_name, main_handle, main_dt, _ := parse_mastodon_meta(doc, main_status)
	_, host, _, _, _ := net.split_url(base_url, context.temp_allocator)
	host = strings.trim_prefix(host, "www.")
	if at := strings.last_index_byte(main_handle, '@'); at > 0 && at + 1 < len(main_handle) {
		host = main_handle[at + 1:]
	}
	meta := Struct_Meta {
		title     = len(main_name) > 0 && len(host) > 0 ? fmt.tprintf("Post by %s on %s", main_name, host) : main_name,
		author    = main_name,
		site      = host,
		published = iso_date_prefix(main_dt),
		url       = base_url,
	}

	b := strings.builder_make(0, 2048, allocator)
	strings.write_string(&b, extract_mastodon_body(doc, main_status, base_url))

	// Collect replies (.status divs that are not main_status)
	comments := make([dynamic]Comment_Item, context.temp_allocator)
	collect_mastodon_replies(doc, root, main_status, main_name, base_url, &b, &comments)
	write_comments_section(&b, comments[:], true)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
parse_mastodon_meta :: proc(
	doc: ^Document,
	st: Node_ID,
) -> (
	name: string,
	handle: string,
	dt: string,
	url: string,
) {
	if dn := find_desc_class(doc, st, "display-name__html"); dn != NO_NODE {
		name = node_text_trimmed(doc, dn)
	}
	if acc := find_desc_class(doc, st, "display-name__account"); acc != NO_NODE {
		handle = node_text_trimmed(doc, acc)
	}
	if tm := find_first_tag(doc, st, "time"); tm != NO_NODE {
		if d, ok := elem_attr(doc, tm, "datetime"); ok {
			dt = strings.trim_space(d)
		}
		if p := doc.nodes[tm].parent; p != NO_NODE && doc.nodes[p].tag == "a" {
			if href, ok := elem_attr(doc, p, "href"); ok {
				url = strings.trim_space(href)
			}
		}
	}
	if len(url) == 0 {
		if link := find_desc_class(doc, st, "status__relative-time"); link != NO_NODE {
			if href, ok := elem_attr(doc, link, "href"); ok {
				url = strings.trim_space(href)
			}
		}
	}
	return name, handle, dt, url
}

@(private = "file")
extract_mastodon_body :: proc(doc: ^Document, st: Node_ID, base_url: string) -> string {
	b := strings.builder_make(0, 256, context.temp_allocator)
	if txt := find_desc_class(doc, st, "status__content__text"); txt != NO_NODE {
		strings.write_string(&b, node_md_trimmed(doc, txt, base_url))
	}
	if gal := find_desc_class(doc, st, "media-gallery"); gal != NO_NODE {
		// Prefer full-res link href over small preview img src
		if a := find_first_tag(doc, gal, "a"); a != NO_NODE {
			if href, ok := elem_attr(doc, a, "href"); ok && len(strings.trim_space(href)) > 0 {
				alt := ""
				if img := find_first_tag(doc, a, "img"); img != NO_NODE {
					alt, _ = elem_attr(doc, img, "alt")
				}
				if strings.builder_len(b) > 0 {
					strings.write_string(&b, "\n\n")
				}
				fmt.sbprintf(
					&b,
					"![%s](%s)",
					strings.trim_space(alt),
					resolve_url(base_url, strings.trim_space(href), context.temp_allocator),
				)
			}
		}
	}
	if card := find_desc_class(doc, st, "status-card"); card != NO_NODE {
		card_href, _ := elem_attr(doc, card, "href")
		card_href = strings.trim_space(card_href)
		card_title := ""
		if t_el := find_desc_class(doc, card, "status-card__title"); t_el != NO_NODE {
			card_title = node_text_trimmed(doc, t_el)
		}
		card_desc := ""
		if d_el := find_desc_class(doc, card, "status-card__description"); d_el != NO_NODE {
			card_desc = node_text_trimmed(doc, d_el)
		}
		if len(card_href) > 0 {
			res_href := resolve_url(base_url, card_href, context.temp_allocator)
			if img := find_first_tag(doc, card, "img"); img != NO_NODE {
				if isrc := resolve_image_src(doc, img); len(isrc) > 0 {
					res_img := resolve_url(base_url, isrc, context.temp_allocator)
					if strings.builder_len(b) > 0 {
						strings.write_string(&b, "\n\n")
					}
					fmt.sbprintf(&b, "[![%s](%s)](%s)", card_title, res_img, res_href)
				}
			}
			if len(card_title) > 0 {
				if strings.builder_len(b) > 0 {
					strings.write_string(&b, "\n\n")
				}
				fmt.sbprintf(&b, "[%s](%s)", card_title, res_href)
			}
			if len(card_desc) > 0 {
				if strings.builder_len(b) > 0 {
					strings.write_string(&b, "\n\n")
				}
				strings.write_string(&b, card_desc)
			}
		}
	}
	return strings.to_string(b)
}

@(private = "file")
extract_x_2026_thread :: proc(
	doc: ^Document,
	root: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	posts := make([dynamic]Node_ID, context.temp_allocator)
	collect_x_2026_articles(doc, root, &posts)
	if len(posts) == 0 {
		return "", {}
	}
	main_art := posts[0]
	main_name, main_handle, main_dt, _ := parse_x_2026_meta(doc, main_art)
	main_raw_body := extract_x_2026_body(doc, main_art, base_url)
	main_body := main_raw_body
	if len(main_body) == 0 {
		return "", {}
	}

	// Optional nested quoted <article> inside main_art
	quote_art := NO_NODE
	for ch := doc.nodes[main_art].first_child;
	    ch != NO_NODE && quote_art == NO_NODE;
	    ch = doc.nodes[ch].next {
		quote_art = find_first_tag(doc, ch, "article")
	}
	if quote_art != NO_NODE {
		q_name, q_handle, q_dt, _ := parse_x_2026_meta(doc, quote_art)
		q_body := extract_x_2026_body(doc, quote_art, base_url)
		if len(q_body) > 0 {
			qb := strings.builder_make(
				0,
				len(main_body) + len(q_body) + 128,
				context.temp_allocator,
			)
			strings.write_string(&qb, main_body)
			strings.write_string(&qb, "\n\n> **")
			strings.write_string(&qb, format_author_handle(q_name, q_handle))
			strings.write_string(&qb, "**")
			if qd := iso_date_prefix(q_dt); len(qd) > 0 {
				strings.write_string(&qb, " · ")
				strings.write_string(&qb, qd)
			}
			strings.write_string(&qb, "\n> ")
			qit := q_body
			for line in strings.split_lines_iterator(&qit) {
				strings.write_string(&qb, "\n> ")
				strings.write_string(&qb, line)
			}
			main_body = strings.to_string(qb)
		}
	}

	comments := make([dynamic]Comment_Item, context.temp_allocator)
	for i := 1; i < len(posts); i += 1 {
		art := posts[i]
		r_name, r_handle, r_dt, r_url := parse_x_2026_meta(doc, art)
		r_body := extract_x_2026_body(doc, art, base_url)
		if len(r_body) == 0 || r_body == main_raw_body {
			continue
		}
		full_author := format_author_handle(r_name, r_handle)
		resolved := len(r_url) > 0 ? resolve_url(base_url, r_url, context.temp_allocator) : ""
		append(
			&comments,
			Comment_Item {
				author = full_author,
				date = iso_date_prefix(r_dt),
				url = resolved,
				body = r_body,
				depth = 0,
			},
		)
	}

	meta := Struct_Meta {
		author    = len(main_handle) > 0 ? main_handle : main_name,
		site      = "X",
		published = iso_date_prefix(main_dt),
		url       = base_url,
	}
	b := strings.builder_make(0, len(main_body) + 1024, allocator)
	strings.write_string(&b, main_body)
	write_comments_section(&b, comments[:], true)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
collect_x_2026_articles :: proc(doc: ^Document, id: Node_ID, out: ^[dynamic]Node_ID) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			if doc.nodes[ch].tag == "article" {
				if find_by_attr(doc, ch, "data-post-avatar", "true") != NO_NODE {
					append(out, ch)
				}
				ch = doc.nodes[ch].next
				continue
			}
			collect_x_2026_articles(doc, ch, out)
		}
		ch = doc.nodes[ch].next
	}
}

@(private = "file")
parse_x_2026_meta :: proc(
	doc: ^Document,
	art: Node_ID,
) -> (
	name: string,
	handle: string,
	dt: string,
	status_url: string,
) {
	// Check parent wrapper for data-href="/handle/status/..."
	if p := doc.nodes[art].parent; p != NO_NODE {
		if dh, ok := elem_attr(doc, p, "data-href"); ok && strings.contains(dh, "/status/") {
			status_url = strings.trim_space(dh)
		}
	}
	walk :: proc(
		doc: ^Document,
		id: Node_ID,
		root_art: Node_ID,
		name: ^string,
		handle: ^string,
		dt: ^string,
		status_url: ^string,
	) {
		ch := doc.nodes[id].first_child
		for ch != NO_NODE {
			n := &doc.nodes[ch]
			if n.kind == .Element {
				if ch != root_art && n.tag == "article" {
					ch = n.next
					continue
				}
				if n.tag == "time" && len(dt^) == 0 {
					if v, ok := elem_attr(doc, ch, "datetime"); ok {
						dt^ = strings.trim_space(v)
					}
				} else if n.tag == "a" {
					if href, ok := elem_attr(doc, ch, "href"); ok {
						if len(status_url^) == 0 && strings.contains(href, "/status/") {
							status_url^ = strings.trim_space(href)
						}
						if len(name^) == 0 || len(handle^) == 0 {
							txt := node_text_trimmed(doc, ch)
							if len(txt) > 0 && !strings.contains(href, "/status/") {
								if strings.has_prefix(txt, "@") {
									if len(handle^) == 0 {
										handle^ = txt
									}
								} else if len(name^) == 0 &&
								   find_first_tag(doc, ch, "img") == NO_NODE {
									name^ = txt
								}
							}
						}
					}
				}
				walk(doc, ch, root_art, name, handle, dt, status_url)
			}
			ch = n.next
		}
	}
	walk(doc, art, art, &name, &handle, &dt, &status_url)
	return name, handle, dt, status_url
}

@(private = "file")
extract_x_2026_body :: proc(doc: ^Document, art: Node_ID, base_url: string) -> string {
	b := strings.builder_make(0, 512, context.temp_allocator)
	walk :: proc(
		doc: ^Document,
		id: Node_ID,
		root_art: Node_ID,
		base_url: string,
		b: ^strings.Builder,
	) {
		ch := doc.nodes[id].first_child
		for ch != NO_NODE {
			n := &doc.nodes[ch]
			if n.kind == .Element {
				if ch != root_art && n.tag == "article" {
					ch = n.next
					continue
				}
				// Post text blocks are <div dir="auto" lang="..."> (not inside author <a>)
				if n.tag == "div" {
					if _, has_lang := elem_attr(doc, ch, "lang"); has_lang {
						if dir, has_dir := elem_attr(doc, ch, "dir"); has_dir && dir == "auto" {
							txt := node_md_trimmed(doc, ch, base_url)
							if len(txt) > 0 {
								if strings.builder_len(b^) > 0 {
									strings.write_string(b, "\n\n")
								}
								strings.write_string(b, txt)
							}
							ch = n.next
							continue
						}
					}
				}
				// Post media images (pbs.twimg.com/media/, skip profile_images)
				if n.tag == "img" {
					src := resolve_image_src(doc, ch)
					if len(src) > 0 &&
					   contains_fold(src, "/media/") &&
					   !contains_fold(src, "profile_images/") {
						alt, _ := elem_attr(doc, ch, "alt")
						alt_clean := strings.trim_space(alt)
						if strings.index_byte(alt_clean, '\n') >= 0 {
							ab := strings.builder_make(0, len(alt_clean), context.temp_allocator)
							prev_nl := false
							for c in transmute([]u8)alt_clean {
								if c == '\n' || c == '\r' {
									if !prev_nl {
										strings.write_byte(&ab, ' ')
										prev_nl = true
									}
								} else {
									strings.write_byte(&ab, c)
									prev_nl = false
								}
							}
							alt_clean = strings.to_string(ab)
						}
						if strings.builder_len(b^) > 0 {
							strings.write_string(b, "\n\n")
						}
						fmt.sbprintf(
							b,
							"![%s](%s)",
							alt_clean,
							resolve_url(base_url, src, context.temp_allocator),
						)
					}
				}
				walk(doc, ch, root_art, base_url, b)
			}
			ch = n.next
		}
	}
	walk(doc, art, art, base_url, &b)
	return strings.to_string(b)
}

@(private = "file")
collect_mastodon_replies :: proc(
	doc: ^Document,
	id: Node_ID,
	main_status: Node_ID,
	main_author: string,
	base_url: string,
	main_b: ^strings.Builder,
	comments: ^[dynamic]Comment_Item,
) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element && ch != main_status {
			if n.tag == "div" &&
			   has_class_token(doc, ch, "status") &&
			   !has_class_token(doc, ch, "detailed-status") {
				name, handle, dt, r_url := parse_mastodon_meta(doc, ch)
				body := extract_mastodon_body(doc, ch, base_url)
				if len(body) > 0 {
					if len(main_author) > 0 &&
					   strings.equal_fold(name, main_author) &&
					   len(comments) == 0 {
						strings.write_string(main_b, "\n\n---\n\n")
						strings.write_string(main_b, body)
					} else {
						full_author := format_author_handle(name, handle)
						resolved :=
							len(r_url) > 0 ? resolve_url(base_url, r_url, context.temp_allocator) : ""
						append(
							comments,
							Comment_Item {
								author = full_author,
								date = iso_date_prefix(dt),
								url = resolved,
								body = body,
								depth = 0,
							},
						)
					}
				}
				ch = n.next
				continue
			}
			collect_mastodon_replies(doc, ch, main_status, main_author, base_url, main_b, comments)
		}
		ch = n.next
	}
}

// --- 6. GitHub PR / Issue Discussion ---

@(private = "file")
extract_github_pr :: proc(
	doc: ^Document,
	discussion: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	nodes := make([dynamic]Node_ID, context.temp_allocator)
	collect_gh_comments(doc, discussion, &nodes)
	if len(nodes) == 0 {
		return "", {}
	}
	meta := Struct_Meta {
		url = base_url,
	}
	if t := find_first_tag(doc, doc_root(doc), "title"); t != NO_NODE {
		meta.title = node_text_trimmed(doc, t)
	}
	if a := find_desc_class(doc, nodes[0], "author"); a != NO_NODE {
		meta.author = node_text_trimmed(doc, a)
	}
	if rt := find_first_tag(doc, nodes[0], "relative-time"); rt != NO_NODE {
		if dt, ok := elem_attr(doc, rt, "datetime"); ok {
			meta.published = strings.trim_space(dt)
		}
	}
	// Derive site "GitHub - owner/repo" from base_url if possible
	if _, host, path, _, _ := net.split_url(base_url, context.temp_allocator);
	   strings.equal_fold(host, "github.com") {
		p := strings.trim_left(path, "/")
		s1 := strings.index_byte(p, '/')
		if s1 > 0 {
			rest := p[s1 + 1:]
			s2 := strings.index_byte(rest, '/')
			repo := s2 > 0 ? p[:s1 + 1 + s2] : p
			meta.site = fmt.tprintf("GitHub - %s", repo)
		} else {
			meta.site = "GitHub"
		}
	} else {
		meta.site = "GitHub"
	}

	op_body := ""
	if mb := find_desc_class(doc, nodes[0], "markdown-body"); mb != NO_NODE {
		op_body = node_md_trimmed(doc, mb, base_url)
	}
	comments := make([dynamic]Comment_Item, context.temp_allocator)
	for cn in nodes[1:] {
		mb := find_desc_class(doc, cn, "markdown-body")
		if mb == NO_NODE {
			continue
		}
		body := node_md_trimmed(doc, mb, base_url)
		if len(body) == 0 {
			continue
		}
		author := ""
		if a := find_desc_class(doc, cn, "author"); a != NO_NODE {
			author = node_text_trimmed(doc, a)
		}
		date := ""
		if rt := find_first_tag(doc, cn, "relative-time"); rt != NO_NODE {
			if dt, ok := elem_attr(doc, rt, "datetime"); ok {
				date = iso_date_prefix(dt)
			}
		}
		append(&comments, Comment_Item{author = author, date = date, body = body, depth = 0})
	}

	b := strings.builder_make(0, 2048, allocator)
	strings.write_string(&b, op_body)
	write_comments_section(&b, comments[:], true)
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

@(private = "file")
collect_gh_comments :: proc(doc: ^Document, id: Node_ID, out: ^[dynamic]Node_ID) {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		n := &doc.nodes[ch]
		if n.kind == .Element {
			if n.tag == "div" &&
			   (has_class_token(doc, ch, "timeline-comment") ||
					   has_class_token(doc, ch, "review-comment")) {
				append(out, ch)
				ch = n.next
				continue
			}
			collect_gh_comments(doc, ch, out)
		}
		ch = n.next
	}
}

// --- 7. Substack Note ---

@(private = "file")
extract_substack_note :: proc(
	doc: ^Document,
	root: Node_ID,
	permalink_unit: Node_ID,
	first_note: Node_ID,
	base_url: string,
	allocator := context.allocator,
) -> (
	string,
	Struct_Meta,
) {
	_ = root
	note_body := first_note
	if permalink_unit != NO_NODE {
		if pm := find_desc_class(doc, permalink_unit, "FeedProseMirror"); pm != NO_NODE {
			note_body = pm
		}
	}
	meta := Struct_Meta {
		site = "Substack",
		url  = base_url,
	}
	og_img := ""
	if head := find_first_tag(doc, doc_root(doc), "head"); head != NO_NODE {
		ch := doc.nodes[head].first_child
		for ch != NO_NODE {
			if doc.nodes[ch].kind == .Element && doc.nodes[ch].tag == "meta" {
				prop, _ := elem_attr(doc, ch, "property")
				val, _ := elem_attr(doc, ch, "content")
				if prop == "og:title" {
					meta.title = strings.trim_space(val)
					if idx := strings.index(meta.title, " (@"); idx > 0 {
						meta.author = strings.trim_space(meta.title[:idx])
					}
				} else if prop == "og:image" {
					og_img = strings.trim_space(val)
				}
			}
			ch = doc.nodes[ch].next
		}
	}

	body := node_md_trimmed(doc, note_body, base_url)
	b := strings.builder_make(0, 1024, allocator)
	strings.write_string(&b, body)
	if len(og_img) > 0 && !strings.contains(body, og_img) {
		strings.write_string(&b, "\n\n![](")
		strings.write_string(&b, og_img)
		strings.write_byte(&b, ')')
	}
	strings.write_byte(&b, '\n')
	return strings.to_string(b), meta
}

// --- Shared small DOM helpers ---

find_desc_class :: proc(doc: ^Document, id: Node_ID, cls_tok: string) -> Node_ID {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			if has_class_token(doc, ch, cls_tok) {
				return ch
			}
			if found := find_desc_class(doc, ch, cls_tok); found != NO_NODE {
				return found
			}
		}
		ch = doc.nodes[ch].next
	}
	return NO_NODE
}

@(private = "file")
find_direct_child_class :: proc(doc: ^Document, id: Node_ID, cls_tok: string) -> Node_ID {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element && has_class_token(doc, ch, cls_tok) {
			return ch
		}
		ch = doc.nodes[ch].next
	}
	return NO_NODE
}

@(private = "file")
find_desc_href_prefix :: proc(doc: ^Document, id: Node_ID, prefix: string) -> Node_ID {
	ch := doc.nodes[id].first_child
	for ch != NO_NODE {
		if doc.nodes[ch].kind == .Element {
			if doc.nodes[ch].tag == "a" {
				if href, ok := elem_attr(doc, ch, "href");
				   ok && strings.has_prefix(strings.trim_space(href), prefix) {
					return ch
				}
			}
			if found := find_desc_href_prefix(doc, ch, prefix); found != NO_NODE {
				return found
			}
		}
		ch = doc.nodes[ch].next
	}
	return NO_NODE
}

@(private = "file")
parse_ascii_int :: proc(s: string) -> int {
	val := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= '0' && c <= '9' {
			val = val * 10 + int(c - '0')
		} else if val > 0 {
			break
		}
	}
	return val
}
