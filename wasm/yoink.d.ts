export interface ExtractOptions {
	baseUrl?: string;
	selector?: string;
	contentType?: string;
	format?: "md" | "html" | "json";
	full?: boolean;
	article?: boolean;
	frontmatter?: boolean;
	raw?: boolean;
}

export type ParseOptions = Omit<ExtractOptions, "format" | "frontmatter">;

export interface ParseResult {
	title: string;
	author: string;
	description: string;
	published: string;
	site: string;
	domain: string;
	language: string;
	image: string;
	favicon: string;
	url: string;
	wordCount: number;
	content: string;
}

export interface YoinkWasm {
	extract(html: string, opts?: ExtractOptions): string;
	parse(html: string, opts?: ParseOptions): ParseResult;
}

export function loadYoink(
	wasmSource?:
		string | URL | Response | WebAssembly.Module | ArrayBuffer | ArrayBufferView,
): Promise<YoinkWasm>;
