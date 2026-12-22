#+build freestanding
package yoink

import "base:runtime"
import "core:mem"
import "core:mem/virtual"

@(private = "file")
WASM_Flag :: enum u32 {
	HTML        = 0,
	Full        = 1,
	Raw         = 2,
	Article     = 3,
	Frontmatter = 4,
	JSON        = 5,
}

@(private = "file")
WASM_Flags :: bit_set[WASM_Flag;u32]

@(private = "file")
wasm_arena: virtual.Arena
@(private = "file")
wasm_temp: virtual.Arena
@(private = "file")
wasm_ready: bool
@(private = "file")
last_out_ptr: rawptr
@(private = "file")
last_out_len: i32

@(private = "file")
ensure_arenas :: proc() {
	if wasm_ready {
		return
	}
	wasm_arena.flags = {.Single_Thread}
	wasm_temp.flags = {.Single_Thread}
	_ = virtual.arena_init_growing(&wasm_arena)
	_ = virtual.arena_init_growing(&wasm_temp)
	wasm_ready = true
}

@(private = "file")
str_from_parts :: #force_inline proc(ptr: [^]u8, n: i32) -> string {
	return n > 0 ? string(ptr[:n]) : ""
}

@(export)
yoink_reset :: proc "c" () {
	context = runtime.default_context()
	ensure_arenas()
	virtual.arena_free_all(&wasm_arena)
	virtual.arena_free_all(&wasm_temp)
	last_out_ptr = nil
	last_out_len = 0
}

@(export)
yoink_alloc :: proc "c" (size: i32) -> rawptr {
	if size <= 0 {
		return nil
	}
	context = runtime.default_context()
	ensure_arenas()
	ptr, err := mem.alloc(int(size), 8, virtual.arena_allocator(&wasm_arena))
	if err != nil {
		return nil
	}
	return ptr
}

@(export)
yoink_extract :: proc "c" (
	html_ptr: [^]u8,
	html_len: i32,
	base_ptr: [^]u8,
	base_len: i32,
	sel_ptr: [^]u8,
	sel_len: i32,
	ct_ptr: [^]u8,
	ct_len: i32,
	raw_flags: u32,
) -> i32 {
	context = runtime.default_context()
	ensure_arenas()
	context.allocator = virtual.arena_allocator(&wasm_arena)
	context.temp_allocator = virtual.arena_allocator(&wasm_temp)

	flags := transmute(WASM_Flags)raw_flags
	opts := Extract_Options {
		format       = .JSON in flags ? .json : (.HTML in flags ? .html : .md),
		css_selector = str_from_parts(sel_ptr, sel_len),
		base_url     = str_from_parts(base_ptr, base_len),
		content_type = str_from_parts(ct_ptr, ct_len),
		full         = .Full in flags,
		article      = .Article in flags,
		frontmatter  = .Frontmatter in flags,
		raw          = .Raw in flags,
	}

	out, err := extract_content(str_from_parts(html_ptr, html_len), opts, context.allocator)
	if len(err) > 0 {
		last_out_ptr = raw_data(err)
		last_out_len = i32(len(err))
		return -1
	}
	last_out_ptr = raw_data(out)
	last_out_len = i32(len(out))
	return 0
}

@(export)
yoink_out_ptr :: proc "c" () -> rawptr {
	return last_out_ptr
}

@(export)
yoink_out_len :: proc "c" () -> i32 {
	return last_out_len
}
