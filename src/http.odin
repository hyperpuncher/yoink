#+build !freestanding
package yoink

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:strings"
import "vendor:curl"

DEFAULT_USER_AGENT :: "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36"
MAX_RESPONSE_BYTES :: 50 * 1024 * 1024

HTTP_Options :: struct {
	timeout_secs: int,
	proxy:        string,
	concurrency:  int,
	headers:      []string,
}

HTTP_Response :: struct {
	status_code:  int,
	final_url:    string,
	content_type: string,
	body:         [dynamic]u8,
	err_msg:      string,
}

http_response_destroy :: proc(res: ^HTTP_Response) {
	delete(res.final_url)
	delete(res.content_type)
	delete(res.body)
	delete(res.err_msg)
	res^ = {}
}

// Build Accept-Encoding in zstd > br > gzip > deflate order based on compiled libcurl codecs.
build_accept_encoding :: proc(features: c.int, allocator := context.allocator) -> string {
	b := strings.builder_make(0, 32, allocator)
	append_enc :: proc(b: ^strings.Builder, enc: string) {
		if strings.builder_len(b^) > 0 {
			strings.write_string(b, ", ")
		}
		strings.write_string(b, enc)
	}
	if (features & curl.VERSION_ZSTD) != 0 {
		append_enc(&b, "zstd")
	}
	if (features & curl.VERSION_BROTLI) != 0 {
		append_enc(&b, "br")
	}
	if (features & curl.VERSION_LIBZ) != 0 {
		append_enc(&b, "gzip")
		append_enc(&b, "deflate")
	}
	return strings.to_string(b)
}

@(private = "file")
Write_Ctx :: struct {
	body:      ^[dynamic]u8,
	ctx:       runtime.Context,
	too_large: bool,
}

@(private = "file")
curl_write_cb :: proc "c" (
	ptr: [^]u8,
	size: c.size_t,
	nmemb: c.size_t,
	userdata: rawptr,
) -> c.size_t {
	total := size * nmemb
	if total == 0 {
		return 0
	}
	wc := (^Write_Ctx)(userdata)
	context = wc.ctx
	if len(wc.body^) + int(total) > MAX_RESPONSE_BYTES {
		wc.too_large = true
		return 0
	}
	append(wc.body, ..ptr[:total])
	return total
}

@(private = "file")
make_request_headers :: proc(extra: []string) -> ^curl.slist {
	headers: ^curl.slist
	headers = curl.slist_append(
		headers,
		"Accept: text/markdown, text/html;q=0.9, application/xhtml+xml;q=0.8, */*;q=0.5",
	)
	headers = curl.slist_append(headers, "Accept-Language: en-US,en;q=0.9")
	for h in extra {
		if len(h) > 0 {
			headers = curl.slist_append(
				headers,
				strings.clone_to_cstring(h, context.temp_allocator),
			)
		}
	}
	return headers
}

@(private = "file")
preferred_encoding_cstring :: proc() -> cstring {
	if vinfo := curl.version_info(curl.VERSION_NOW); vinfo != nil {
		enc := build_accept_encoding(vinfo.features, context.temp_allocator)
		return strings.clone_to_cstring(enc, context.temp_allocator)
	}
	return cstring("")
}

@(private = "file")
configure_easy_handle :: proc(
	handle: ^curl.CURL,
	url: string,
	opts: HTTP_Options,
	headers: ^curl.slist,
	enc_c: cstring,
	wc: ^Write_Ctx,
) {
	url_c := strings.clone_to_cstring(url, context.temp_allocator)
	curl.easy_setopt(handle, .URL, url_c)
	curl.easy_setopt(handle, .FOLLOWLOCATION, c.long(1))
	curl.easy_setopt(handle, .MAXREDIRS, c.long(10))
	curl.easy_setopt(handle, .USERAGENT, cstring(DEFAULT_USER_AGENT))
	curl.easy_setopt(handle, .NOSIGNAL, c.long(1))
	curl.easy_setopt(handle, .ACCEPT_ENCODING, enc_c)
	curl.easy_setopt(handle, .HTTPHEADER, headers)


	timeout := opts.timeout_secs > 0 ? opts.timeout_secs : 30
	curl.easy_setopt(handle, .TIMEOUT, c.long(timeout))
	curl.easy_setopt(handle, .CONNECTTIMEOUT, c.long(min(timeout, 15)))

	if len(opts.proxy) > 0 {
		proxy_c := strings.clone_to_cstring(opts.proxy, context.temp_allocator)
		curl.easy_setopt(handle, .PROXY, proxy_c)
	}

	curl.easy_setopt(handle, .MAXFILESIZE_LARGE, curl.off_t(MAX_RESPONSE_BYTES))
	curl.easy_setopt(handle, .WRITEFUNCTION, curl_write_cb)
	curl.easy_setopt(handle, .WRITEDATA, wc)
}

@(private = "file")
finalize_easy_response :: proc(
	handle: ^curl.CURL,
	url: string,
	code: curl.code,
	too_large: bool,
	res: ^HTTP_Response,
	allocator := context.allocator,
) {
	if too_large || code == .E_FILESIZE_EXCEEDED {
		res.err_msg = strings.clone("response exceeds 50 MB limit", allocator)
		return
	}
	if code != .E_OK {
		msg := string(curl.easy_strerror(code))
		res.err_msg = fmt.aprintf("request failed: %s", msg, allocator = allocator)
		return
	}

	status_code: c.long
	curl.easy_getinfo(handle, .RESPONSE_CODE, &status_code)
	res.status_code = int(status_code)

	eff_url: cstring
	if curl.easy_getinfo(handle, .EFFECTIVE_URL, &eff_url) == .E_OK && eff_url != nil {
		res.final_url = strings.clone(string(eff_url), allocator)
	} else {
		res.final_url = strings.clone(url, allocator)
	}

	ct: cstring
	if curl.easy_getinfo(handle, .CONTENT_TYPE, &ct) == .E_OK && ct != nil {
		res.content_type = strings.clone(string(ct), allocator)
	}

	if res.status_code >= 400 {
		res.err_msg = fmt.aprintf("HTTP %d", res.status_code, allocator = allocator)
	}
}

http_get :: proc(
	url: string,
	opts: HTTP_Options,
	allocator := context.allocator,
) -> (
	res: HTTP_Response,
	err_msg: string,
) {
	context.allocator = allocator

	curl.global_init(curl.GLOBAL_DEFAULT)
	defer curl.global_cleanup()

	handle := curl.easy_init()
	if handle == nil {
		return {}, strings.clone("failed to initialize libcurl")
	}
	defer curl.easy_cleanup(handle)

	headers := make_request_headers(opts.headers)
	defer curl.slist_free_all(headers)

	res.body = make([dynamic]u8, 0, 16 * 1024, allocator)
	wc := Write_Ctx {
		body = &res.body,
		ctx  = context,
	}
	configure_easy_handle(handle, url, opts, headers, preferred_encoding_cstring(), &wc)

	code := curl.easy_perform(handle)
	finalize_easy_response(handle, url, code, wc.too_large, &res, allocator)
	if len(res.err_msg) > 0 {
		err := res.err_msg
		res.err_msg = ""
		http_response_destroy(&res)
		return {}, err
	}
	return res, ""
}

// Fetch multiple URLs concurrently over shared HTTP/2 + TLS connections via curl_multi.
http_get_batch :: proc(
	urls: []string,
	opts: HTTP_Options,
	allocator := context.allocator,
) -> []HTTP_Response {
	context.allocator = allocator
	results := make([]HTTP_Response, len(urls), allocator)
	if len(urls) == 0 {
		return results
	}

	curl.global_init(curl.GLOBAL_DEFAULT)
	defer curl.global_cleanup()

	multi := curl.multi_init()
	if multi == nil {
		for i in 0 ..< len(urls) {
			results[i].err_msg = strings.clone("failed to initialize libcurl multi", allocator)
		}
		return results
	}
	defer curl.multi_cleanup(multi)

	concurrency := opts.concurrency > 0 ? opts.concurrency : 8
	curl.multi_setopt(multi, .PIPELINING, c.long(curl.PIPE_MULTIPLEX))
	curl.multi_setopt(multi, .MAX_TOTAL_CONNECTIONS, c.long(concurrency))
	curl.multi_setopt(multi, .MAX_HOST_CONNECTIONS, c.long(concurrency))

	headers := make_request_headers(opts.headers)
	defer curl.slist_free_all(headers)
	enc_c := preferred_encoding_cstring()

	// Slice backing stays stable while transfers are in flight.
	wctxs := make([]Write_Ctx, len(urls), context.temp_allocator)
	next_idx := 0
	in_flight := 0
	running: c.int = 1

	for in_flight > 0 || next_idx < len(urls) {
		for in_flight < concurrency && next_idx < len(urls) {
			idx := next_idx
			next_idx += 1

			h := curl.easy_init()
			if h == nil {
				results[idx].err_msg = strings.clone(
					"failed to initialize libcurl handle",
					allocator,
				)
				continue
			}
			results[idx].body = make([dynamic]u8, 0, 16 * 1024, allocator)
			wctxs[idx] = Write_Ctx {
				body = &results[idx].body,
				ctx  = context,
			}
			configure_easy_handle(h, urls[idx], opts, headers, enc_c, &wctxs[idx])
			curl.easy_setopt(h, .PRIVATE, rawptr(uintptr(idx)))

			if curl.multi_add_handle(multi, h) != .OK {
				curl.easy_cleanup(h)
				results[idx].err_msg = strings.clone("failed to queue transfer", allocator)
				continue
			}
			in_flight += 1
		}

		if in_flight == 0 {
			break
		}

		curl.multi_perform(multi, &running)

		msgs_left: c.int
		for {
			msg := curl.multi_info_read(multi, &msgs_left)
			if msg == nil {
				break
			}
			if msg.msg != .DONE {
				continue
			}
			h := msg.easy_handle
			priv: rawptr
			curl.easy_getinfo(h, .PRIVATE, &priv)
			idx := int(uintptr(priv))

			finalize_easy_response(
				h,
				urls[idx],
				msg.data.result,
				wctxs[idx].too_large,
				&results[idx],
				allocator,
			)
			curl.multi_remove_handle(multi, h)
			curl.easy_cleanup(h)
			in_flight -= 1
		}

		if in_flight > 0 && running > 0 && (in_flight == concurrency || next_idx == len(urls)) {
			numfds: c.int
			curl.multi_poll(multi, nil, 0, 200, &numfds)
		}
	}

	return results
}
