// Minimal zero-dependency ES module wrapper for yoink.wasm (freestanding_wasm32).
const encoder = new TextEncoder();
const decoder = new TextDecoder();

async function instantiate(source) {
	if (source instanceof WebAssembly.Module) {
		return WebAssembly.instantiate(source, {});
	}
	if (source instanceof ArrayBuffer || ArrayBuffer.isView(source)) {
		return (await WebAssembly.instantiate(source, {})).instance;
	}
	const target = source ?? new URL("./yoink.wasm", import.meta.url);
	if (target instanceof URL && target.protocol === "file:") {
		const { readFile } = await import("node:fs/promises");
		return (await WebAssembly.instantiate(await readFile(target), {})).instance;
	}
	const response = target instanceof Response ? target : await fetch(target);
	if (
		typeof WebAssembly.instantiateStreaming === "function" &&
		response.headers.get("content-type")?.includes("application/wasm")
	) {
		return (await WebAssembly.instantiateStreaming(response, {})).instance;
	}
	return (await WebAssembly.instantiate(await response.arrayBuffer(), {})).instance;
}

export async function loadYoink(wasmSource) {
	const instance = await instantiate(wasmSource);
	const ex = instance.exports;

	function writeStr(s) {
		if (!s) return [0, 0];
		const bytes = encoder.encode(s);
		const ptr = ex.yoink_alloc(bytes.length);
		if (!ptr) throw new Error("yoink: wasm allocation failed");
		new Uint8Array(ex.memory.buffer, ptr, bytes.length).set(bytes);
		return [ptr, bytes.length];
	}

	return {
		extract(html, opts = {}) {
			ex.yoink_reset();
			const [hPtr, hLen] = writeStr(html);
			const [bPtr, bLen] = writeStr(opts.baseUrl);
			const [sPtr, sLen] = writeStr(opts.selector);
			const [cPtr, cLen] = writeStr(opts.contentType);
			const flags =
				(opts.format === "html" ? 1 : 0) |
				(opts.full ? 2 : 0) |
				(opts.raw ? 4 : 0) |
				(opts.article ? 8 : 0) |
				(opts.frontmatter ? 16 : 0) |
				(opts.format === "json" ? 32 : 0);

			const rc = ex.yoink_extract(
				hPtr,
				hLen,
				bPtr,
				bLen,
				sPtr,
				sLen,
				cPtr,
				cLen,
				flags,
			);
			const outPtr = ex.yoink_out_ptr();
			const outLen = ex.yoink_out_len();
			const out =
				outLen > 0
					? decoder.decode(new Uint8Array(ex.memory.buffer, outPtr, outLen))
					: "";
			if (rc !== 0) {
				throw new Error(out || "yoink: extraction failed");
			}
			return out;
		},
		parse(html, opts = {}) {
			const raw = this.extract(html, {
				...opts,
				article: opts.article ?? true,
				format: "json",
			});
			return JSON.parse(raw);
		},
	};
}
