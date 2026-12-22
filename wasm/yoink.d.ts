export interface ExtractOptions {
	baseUrl?: string;
	selector?: string;
	contentType?: string;
	format?: "md" | "html";
	full?: boolean;
	article?: boolean;
	frontmatter?: boolean;
	raw?: boolean;
}

export interface YoinkWasm {
	extract(html: string, opts?: ExtractOptions): string;
}

export function loadYoink(
	wasmSource?:
		string | URL | Response | WebAssembly.Module | ArrayBuffer | ArrayBufferView,
): Promise<YoinkWasm>;
