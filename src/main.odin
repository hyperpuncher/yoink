#+build !freestanding
package yoink

import "core:fmt"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

VERSION :: #config(VERSION, "dev")

CLI_Options :: struct {
	urls:            [dynamic]string,
	headers:         [dynamic]string,
	output:          string,
	out_dir:         string,
	selector:        string,
	base_url:        string,
	format:          Output_Format,
	explicit_format: bool,
	timeout:         int,
	concurrency:     int,
	proxy:           string,
	full:            bool,
	article:         bool,
	frontmatter:     bool,
	raw:             bool,
	show_help:       bool,
	show_version:    bool,
}

USAGE :: `Usage:
	yoink <url|file|->... [options]

Options:
	-o, --output <path>       Write single-URL output to file instead of stdout
	    --out-dir <dir>       Write one file per URL into directory
	-s, --select <selector>   CSS selector to extract matching elements
	-f, --format <fmt>        Output format: md, html, json (default: md, or inferred from -o)
	-H, --header <hdr>        Add custom HTTP header (repeatable)
	    --base-url <url>      Base URL for relative links (stdin or local files)
	-c, --concurrency <n>     Max parallel transfers for multiple URLs (default: 8)
	    --timeout <secs>      Request timeout in seconds (default: 30)
	    --proxy <url>         HTTP or SOCKS proxy URL
	    --full                Extract full <body> instead of <main> fallback
	    --article             Prefer <article> and strip nav/aside/footer/header chrome
	    --frontmatter         Prepend YAML frontmatter (title, author, description, published, site, url)
	    --raw                 Disable default AI sanitization
	    --version             Show version
	-h, --help                Show this help message
`

parse_args :: proc(
	args: []string,
	allocator := context.allocator,
) -> (
	opts: CLI_Options,
	err_msg: string,
) {
	urls := make([dynamic]string, allocator)
	headers := make([dynamic]string, allocator)
	keep_allocs := false
	defer if !keep_allocs {
		delete(urls)
		delete(headers)
	}

	opts.format = .md
	opts.timeout = 30
	opts.concurrency = 8

	i := 1
	for i < len(args) {
		arg := args[i]
		if arg == "-h" || arg == "--help" {
			opts.show_help = true
			opts.urls = urls
			opts.headers = headers
			keep_allocs = true
			return opts, ""
		}
		if arg == "--version" {
			opts.show_version = true
			opts.urls = urls
			opts.headers = headers
			keep_allocs = true
			return opts, ""
		}
		if arg == "--full" {
			opts.full = true
			i += 1
			continue
		}
		if arg == "--article" {
			opts.article = true
			i += 1
			continue
		}
		if arg == "--frontmatter" {
			opts.frontmatter = true
			i += 1
			continue
		}
		if arg == "--raw" {
			opts.raw = true
			i += 1
			continue
		}

		if val, ok, missing := take_flag_value(args, &i, "-o", "--output"); ok {
			if missing {
				return {}, "missing value for --output"
			}
			opts.output = val
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "", "--out-dir"); ok {
			if missing {
				return {}, "missing value for --out-dir"
			}
			opts.out_dir = val
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "-s", "--select"); ok {
			if missing {
				return {}, "missing value for --select"
			}
			opts.selector = val
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "", "--css-selector"); ok {
			if missing {
				return {}, "missing value for --css-selector"
			}
			opts.selector = val
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "-f", "--format"); ok {
			if missing {
				return {}, "missing value for --format"
			}
			fmt_val, fmt_ok := parse_format(val)
			if !fmt_ok {
				return {}, "invalid format (expected md or html)"
			}
			opts.format = fmt_val
			opts.explicit_format = true
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "-c", "--concurrency"); ok {
			if missing {
				return {}, "missing value for --concurrency"
			}
			n, parse_ok := strconv.parse_int(val)
			if !parse_ok || n <= 0 {
				return {}, "invalid --concurrency value (expected positive integer)"
			}
			opts.concurrency = n
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "", "--timeout"); ok {
			if missing {
				return {}, "missing value for --timeout"
			}
			n, parse_ok := strconv.parse_int(val)
			if !parse_ok || n <= 0 {
				return {}, "invalid --timeout value (expected positive integer)"
			}
			opts.timeout = n
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "-H", "--header"); ok {
			if missing {
				return {}, "missing value for --header"
			}
			append(&headers, val)
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "", "--base-url"); ok {
			if missing {
				return {}, "missing value for --base-url"
			}
			opts.base_url = val
			continue
		}
		if val, ok, missing := take_flag_value(args, &i, "", "--proxy"); ok {
			if missing {
				return {}, "missing value for --proxy"
			}
			opts.proxy = val
			continue
		}

		if arg != "-" && strings.has_prefix(arg, "-") {
			return {}, "unknown flag"
		}
		append(&urls, arg)
		i += 1
	}

	if len(urls) == 0 {
		return {}, "missing required <url>"
	}
	if len(opts.output) > 0 && len(opts.out_dir) > 0 {
		return {}, "cannot combine --output and --out-dir"
	}
	if len(urls) > 1 && len(opts.output) > 0 {
		return {}, "use --out-dir when fetching multiple URLs"
	}
	if len(opts.output) > 0 && !opts.explicit_format {
		opts.format = infer_format_from_path(opts.output)
	}
	opts.urls = urls
	opts.headers = headers
	keep_allocs = true
	return opts, ""
}

@(private = "file")
take_flag_value :: proc(
	args: []string,
	idx: ^int,
	short_flag: string,
	long_flag: string,
) -> (
	val: string,
	matched: bool,
	missing: bool,
) {
	arg := args[idx^]
	if (len(short_flag) > 0 && arg == short_flag) || (len(long_flag) > 0 && arg == long_flag) {
		if idx^ + 1 >= len(args) {
			idx^ += 1
			return "", true, true
		}
		val = args[idx^ + 1]
		idx^ += 2
		return val, true, false
	}
	if len(long_flag) > 0 &&
	   strings.has_prefix(arg, long_flag) &&
	   len(arg) > len(long_flag) &&
	   arg[len(long_flag)] == '=' {
		idx^ += 1
		return arg[len(long_flag) + 1:], true, false
	}
	return "", false, false
}

parse_format :: proc(s: string) -> (Output_Format, bool) {
	switch s {
	case "md", "markdown":
		return .md, true
	case "html", "htm":
		return .html, true
	case "json":
		return .json, true
	}
	return .md, false
}

format_extension :: proc(f: Output_Format) -> string {
	switch f {
	case .md:
		return ".md"
	case .html:
		return ".html"
	case .json:
		return ".json"
	}
	return ".md"
}

infer_format_from_path :: proc(path: string) -> Output_Format {
	ext := filepath.ext(path)
	if strings.equal_fold(ext, ".html") || strings.equal_fold(ext, ".htm") {
		return .html
	}
	if strings.equal_fold(ext, ".json") {
		return .json
	}
	return .md
}

url_to_rel_path :: proc(
	raw_url: string,
	include_host: bool,
	format: Output_Format,
	allocator := context.allocator,
) -> string {
	_, host, path, _, _ := net.split_url(raw_url, context.temp_allocator)
	clean := strings.trim(path, "/")
	if len(clean) == 0 {
		clean = "index"
	} else if strings.has_suffix(clean, ".html") {
		clean = clean[:len(clean) - len(".html")]
	} else if strings.has_suffix(clean, ".htm") {
		clean = clean[:len(clean) - len(".htm")]
	}

	b := strings.builder_make(0, len(host) + len(clean) + 16, allocator)
	if include_host && len(host) > 0 {
		for c in transmute([]u8)host {
			switch c {
			case ':', '/', '\\':
				strings.write_byte(&b, '_')
			case:
				strings.write_byte(&b, c)
			}
		}
		strings.write_byte(&b, '/')
	}
	for c in transmute([]u8)clean {
		switch c {
		case '\\', ':', '*', '?', '"', '<', '>', '|':
			strings.write_byte(&b, '_')
		case:
			strings.write_byte(&b, c)
		}
	}
	strings.write_string(&b, format_extension(format))
	return strings.to_string(b)
}

@(private = "file")
ensure_parent_dir :: proc(file_path: string) -> bool {
	dir := filepath.dir(file_path)
	if len(dir) == 0 || dir == "." {
		return true
	}
	if err := os.make_directory_all(dir); err != nil {
		return os.is_dir(dir)
	}
	return true
}

@(private = "file")
has_multiple_hosts :: proc(urls: []string) -> bool {
	first_host := ""
	for u in urls {
		_, host, _, _, _ := net.split_url(u, context.temp_allocator)
		if len(first_host) == 0 {
			first_host = host
		} else if host != first_host {
			return true
		}
	}
	return false
}

normalize_input_url :: proc(raw: string, allocator := context.allocator) -> string {
	if strings.contains(raw, "://") {
		return raw
	}
	return strings.concatenate({"https://", raw}, allocator)
}

@(private = "file")
is_local_input :: proc(raw: string) -> bool {
	if raw == "-" ||
	   strings.has_prefix(raw, "file://") ||
	   strings.has_prefix(raw, "/") ||
	   strings.has_prefix(raw, "./") ||
	   strings.has_prefix(raw, "../") {
		return true
	}
	return !strings.contains(raw, "://") && os.is_file(raw)
}

@(private = "file")
Input_Source :: struct {
	body:         string,
	final_url:    string,
	content_type: string,
	err_msg:      string,
}

@(private = "file")
read_local_input :: proc(input: string, allocator := context.allocator) -> Input_Source {
	data: []u8
	err: os.Error
	ct := ""
	if input == "-" {
		data, err = os.read_entire_file(os.stdin, allocator)
	} else {
		path := strings.trim_prefix(input, "file://")
		data, err = os.read_entire_file(path, allocator)
		ext := filepath.ext(path)
		if strings.equal_fold(ext, ".md") || strings.equal_fold(ext, ".markdown") {
			ct = "text/markdown"
		}
	}
	if err != nil {
		return {err_msg = fmt.aprintf("failed to read %s: %v", input, err, allocator = allocator)}
	}
	return {body = string(data), final_url = input, content_type = ct}
}

@(private = "file")
make_extract_options :: proc(opts: CLI_Options, src: Input_Source) -> Extract_Options {
	base := len(opts.base_url) > 0 ? opts.base_url : src.final_url
	if is_local_input(base) {
		base = ""
	}
	return Extract_Options {
		format = opts.format,
		css_selector = opts.selector,
		base_url = base,
		content_type = src.content_type,
		full = opts.full,
		article = opts.article,
		frontmatter = opts.frontmatter,
		raw = opts.raw,
	}
}

main :: proc() {
	arena: virtual.Arena
	arena.flags = {.Single_Thread}
	if err := virtual.arena_init_growing(&arena); err != nil {
		fmt.eprintln("yoink: failed to initialize arena")
		os.exit(1)
	}
	defer virtual.arena_destroy(&arena)
	arena_alloc := virtual.arena_allocator(&arena)

	opts, arg_err := parse_args(os.args, arena_alloc)
	if opts.show_help {
		fmt.print(USAGE)
		return
	}
	if opts.show_version {
		fmt.printfln("yoink %s", VERSION)
		return
	}
	if len(arg_err) > 0 {
		fmt.eprintfln("yoink: %s", arg_err)
		fmt.eprint(USAGE)
		os.exit(2)
	}

	http_opts := HTTP_Options {
		timeout_secs = opts.timeout,
		proxy        = opts.proxy,
		concurrency  = opts.concurrency,
		headers      = opts.headers[:],
	}

	// Single input fast path (no curl_multi overhead)
	if len(opts.urls) == 1 && len(opts.out_dir) == 0 {
		input := opts.urls[0]
		src: Input_Source
		if is_local_input(input) {
			src = read_local_input(input, arena_alloc)
		} else {
			res, io_err := http_get(
				normalize_input_url(input, context.temp_allocator),
				http_opts,
				arena_alloc,
			)
			src = {
				body         = string(res.body[:]),
				final_url    = res.final_url,
				content_type = res.content_type,
				err_msg      = io_err,
			}
		}
		if len(src.err_msg) > 0 {
			fmt.eprintfln("yoink: %s", src.err_msg)
			os.exit(1)
		}
		out, ext_err := extract_content(src.body, make_extract_options(opts, src), arena_alloc)
		if len(ext_err) > 0 {
			fmt.eprintfln("yoink: %s", ext_err)
			os.exit(1)
		}
		if len(opts.output) > 0 {
			if err := os.write_entire_file(opts.output, out); err != nil {
				fmt.eprintfln("yoink: failed to write %s: %v", opts.output, err)
				os.exit(1)
			}
		} else {
			fmt.print(out)
		}
		return
	}

	// Batch path: split local inputs vs HTTP URLs (shared HTTP/2 + TLS connections)
	sources := make([]Input_Source, len(opts.urls), arena_alloc)
	remote_urls := make([dynamic]string, 0, len(opts.urls), arena_alloc)
	remote_idx := make([dynamic]int, 0, len(opts.urls), arena_alloc)
	for raw, i in opts.urls {
		if is_local_input(raw) {
			sources[i] = read_local_input(raw, arena_alloc)
		} else {
			append(&remote_urls, normalize_input_url(raw, arena_alloc))
			append(&remote_idx, i)
		}
	}
	if len(remote_urls) > 0 {
		remote_res := http_get_batch(remote_urls[:], http_opts, arena_alloc)
		for idx, j in remote_idx {
			r := &remote_res[j]
			sources[idx] = {
				body         = string(r.body[:]),
				final_url    = r.final_url,
				content_type = r.content_type,
				err_msg      = r.err_msg,
			}
		}
	}
	include_host := has_multiple_hosts(remote_urls[:])
	failed := false
	printed_any := false

	for i in 0 ..< len(opts.urls) {
		free_all(context.temp_allocator)
		url := opts.urls[i]
		res := &sources[i]
		if len(res.err_msg) > 0 {
			fmt.eprintfln("yoink: %s: %s", url, res.err_msg)
			failed = true
			continue
		}

		out, ext_err := extract_content(res.body, make_extract_options(opts, res^), arena_alloc)
		if len(ext_err) > 0 {
			fmt.eprintfln("yoink: %s: %s", url, ext_err)
			failed = true
			continue
		}

		if len(opts.out_dir) > 0 {
			rel := url_to_rel_path(
				res.final_url,
				include_host,
				opts.format,
				context.temp_allocator,
			)
			dest, _ := filepath.join({opts.out_dir, rel}, context.temp_allocator)
			if !ensure_parent_dir(dest) {
				fmt.eprintfln("yoink: failed to create directory for %s", dest)
				failed = true
				continue
			}
			if err := os.write_entire_file(dest, out); err != nil {
				fmt.eprintfln("yoink: failed to write %s: %v", dest, err)
				failed = true
				continue
			}
		} else {
			if printed_any {
				fmt.print("\n---\n\n")
			}
			fmt.printfln("<!-- source: %s -->\n", res.final_url)
			fmt.print(out)
			printed_any = true
		}
	}

	if failed {
		os.exit(1)
	}
}
