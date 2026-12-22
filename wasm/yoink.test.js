import { describe, expect, test } from "bun:test";
import { readFileSync } from "node:fs";

import { loadYoink } from "./yoink.js";

const yoink = await loadYoink();

describe("loadYoink sources", () => {
	test("loads from Uint8Array and WebAssembly.Module", async () => {
		const bytes = readFileSync(new URL("./yoink.wasm", import.meta.url));
		const fromBytes = await loadYoink(bytes);
		const fromMod = await loadYoink(await WebAssembly.compile(bytes));
		const html = "<body><main><p>Hello wasm.</p></main></body>";
		expect(fromBytes.extract(html)).toBe("Hello wasm.\n");
		expect(fromMod.extract(html)).toBe("Hello wasm.\n");
	});
});

describe("extract and parse", () => {
	test("extracts markdown, html, passthrough, selectors, and rejects invalid selectors", () => {
		const html =
			"<html><head><title>Fast Guide | Acme</title></head><body>" +
			"<nav>Skip</nav><article><h1>Fast Guide</h1><p>Body text.</p></article></body></html>";

		const md = yoink.extract(html, {
			baseUrl: "https://acme.dev/guide",
			article: true,
			frontmatter: true,
		});
		expect(md).toContain("title: Fast Guide\n");
		expect(md).toContain("domain: acme.dev\n");
		expect(md).toContain("Body text.");
		expect(md).not.toContain("Skip");

		const selHtml = yoink.extract(html, { format: "html", selector: "p" });
		expect(selHtml).toBe("<p>Body text.</p>\n");

		const rawMd = yoink.extract("# Direct\u200b MD\n", {
			contentType: "text/markdown; charset=utf-8",
		});
		expect(rawMd).toBe("# Direct MD\n");

		expect(() => yoink.extract(html, { selector: "div[" })).toThrow(
			/invalid CSS selector/i,
		);
	});

	test("parse() returns full typed metadata and structured HN comments", () => {
		const html =
			'<html lang="en_US"><head><title>Fast Parser | Acme</title>' +
			'<meta name="author" content="Jane Doe"><meta name="description" content="Zero-dep extractor">' +
			'<meta property="article:published_time" content="2026-04-01">' +
			'<meta property="og:image" content="/og.png"><link rel="icon" href="/fav.svg"></head>' +
			"<body><article><h1>Fast Parser</h1><p>Hello world from Acme.</p></article></body></html>";

		const doc = yoink.parse(html, { baseUrl: "https://www.acme.dev/post" });
		expect(doc).toEqual({
			title: "Fast Parser",
			author: "Jane Doe",
			description: "Zero-dep extractor",
			published: "2026-04-01",
			site: "Acme",
			domain: "acme.dev",
			language: "en-US",
			image: "https://www.acme.dev/og.png",
			favicon: "https://www.acme.dev/fav.svg",
			url: "https://www.acme.dev/post",
			wordCount: 4,
			content: "Hello world from Acme.",
		});

		const hn =
			'<body><table id="hnmain"><table class="fatitem"><tr class="athing" id="1"><td class="title"><span class="titleline"><a href="https://example.org/p">Post</a></span></td></tr><tr><td class="subtext"><a href="user?id=alice">alice</a><span class="age" title="2026-01-02T10:00:00">1h</span></td></tr></table>' +
			'<table class="comment-tree"><tr class="comtr" id="2"><td class="ind"><img src="s.gif" width="0"></td><td><div class="comhead"><a href="user?id=bob">bob</a><span class="age" title="2026-01-02T11:00:00">1h</span></div><div class="commtext">Great read.</div></td></tr></table></table></body>';
		const thread = yoink.parse(hn, {
			baseUrl: "https://news.ycombinator.com/item?id=1",
		});
		expect(thread.site).toBe("Hacker News");
		expect(thread.domain).toBe("news.ycombinator.com");
		expect(thread.content).toContain(
			"> **bob** · [2026-01-02](https://news.ycombinator.com/item?id=2)",
		);
		expect(thread.content).toContain("> Great read.");
	});
});

describe("multilingual extraction", () => {
	const cases = [
		{
			name: "Japanese (CJK word count + 。 prose + 関連記事)",
			lang: "ja",
			expectedLang: "ja",
			url: "https://example.jp/article",
			title: "高速なHTML抽出",
			body: "これは日本語の記事本文です。句点で終わる自然な文章として正しく認識され、文字数ベースで単語数が計算されます。",
			relatedHeading: "関連記事",
			relatedItem: "別の記事を読む",
			minWords: 45,
		},
		{
			name: "Chinese (BCP 47 zh_CN -> zh-CN + 相关阅读)",
			lang: "zh_CN",
			expectedLang: "zh-CN",
			url: "https://example.cn/post",
			title: "网页正文提取指南",
			body: "这是一段完整的中文正文内容。系统能够准确识别中文句号并统计字数，同时自动过滤末尾的推荐链接。",
			relatedHeading: "相关阅读",
			relatedItem: "更多文章",
			minWords: 40,
		},
		{
			name: "Korean (Hangul syllable word count)",
			lang: "ko",
			expectedLang: "ko",
			url: "https://example.kr/post",
			title: "문서 추출 테스트",
			body: "한국어 본문 추출 테스트입니다. 문장 부호와 한글 음절이 정확하게 처리되어 본문이 그대로 유지됩니다.",
			relatedHeading: "Related Posts",
			relatedItem: "다른 글 보기",
			minWords: 40,
		},
		{
			name: "Arabic (RTL + ؟ sentence punctuation)",
			lang: "ar",
			expectedLang: "ar",
			url: "https://example.ae/post",
			title: "استخراج المحتوى العربي",
			body: "هل يعمل استخراج المقالات العربية بشكل صحيح؟ نعم يحافظ النظام على النص العربي الكامل وعلامات الترقيم دون حذف.",
			relatedHeading: "Related Articles",
			relatedItem: "مقال آخر",
			minWords: 15,
		},
		{
			name: "Russian (Cyrillic + Похожие статьи)",
			lang: "ru",
			expectedLang: "ru",
			url: "https://example.ru/post",
			title: "Извлечение текста",
			body: "Этот абзац проверяет корректное извлечение статей на русском языке и удаление блока похожих материалов в конце страницы.",
			relatedHeading: "Похожие статьи",
			relatedItem: "Другая публикация",
			minWords: 15,
		},
		{
			name: "German (Ähnliche Artikel)",
			lang: "de",
			expectedLang: "de",
			url: "https://example.de/post",
			title: "Artikel Extraktion",
			body: "Dieser Absatz prüft die zuverlässige Extraktion deutscher Artikel sowie das Entfernen weiterführender Links am Ende der Seite.",
			relatedHeading: "Ähnliche Artikel",
			relatedItem: "Mehr lesen",
			minWords: 15,
		},
		{
			name: "French (Articles similaires)",
			lang: "fr",
			expectedLang: "fr",
			url: "https://example.fr/post",
			title: "Extraction de contenu",
			body: "Ce paragraphe vérifie la qualité de l'extraction en français ainsi que la suppression des liens connexes en fin d'article.",
			relatedHeading: "Articles similaires",
			relatedItem: "Lire un autre article",
			minWords: 15,
		},
		{
			name: "Spanish (Artículos relacionados)",
			lang: "es",
			expectedLang: "es",
			url: "https://example.es/post",
			title: "Extracción de artículos",
			body: "Este párrafo comprueba la extracción limpia de artículos en español y la eliminación de enlaces recomendados al final.",
			relatedHeading: "Artículos relacionados",
			relatedItem: "Ver otra entrada",
			minWords: 15,
		},
	];

	test.each(cases)("$name", (c) => {
		const html =
			`<html lang="${c.lang}"><head><title>${c.title}</title></head><body>` +
			`<nav><a href="/">Home</a></nav><article><h1>${c.title}</h1>` +
			`<p>${c.body}</p>` +
			`<h2>${c.relatedHeading}</h2><ul><li><a href="/other">${c.relatedItem}</a></li></ul>` +
			`</article></body></html>`;

		const doc = yoink.parse(html, { baseUrl: c.url });
		expect(doc.language).toBe(c.expectedLang);
		expect(doc.title).toBe(c.title);
		expect(doc.wordCount).toBeGreaterThanOrEqual(c.minWords);
		expect(doc.content).toContain(c.body);
		expect(doc.content).not.toContain(c.relatedHeading);
		expect(doc.content).not.toContain(c.relatedItem);
	});
});
