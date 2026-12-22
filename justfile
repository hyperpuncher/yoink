set shell := ["bash", "-euo", "pipefail", "-c"]

export MSYS_NO_PATHCONV := "1"

exe := if os() == "windows" { ".exe" } else { "" }
pkg_arch := if arch() == "x86_64" { "x64" } else if arch() == "aarch64" { "arm64" } else { error("unsupported arch: " + arch()) }
archive_ext := if os() == "windows" { "zip" } else { "tar.zst" }
tar_cmd := if os() == "windows" { '"$(cygpath -u -S)/tar.exe" -a' } else { "tar --zstd" }

default:
	@just --list

fmt:
	odinfmt -w .
	bun fmt .github wasm package.json README.md skills

check:
	odin check src -vet -vet-cast -strict-style
	odin check src -vet -vet-cast -strict-style -target:darwin_arm64
	odin check src -vet -vet-cast -strict-style -target:windows_amd64
	odin check src -vet -vet-cast -strict-style -target:freestanding_wasm32 -no-entry-point
	if command -v bun >/dev/null 2>&1; then bun lint --type-aware --type-check --max-warnings 0 wasm; fi

check-packaging:
	shellcheck -s bash -e SC2034,SC2154,SC2164 packaging/aur/yoink-git/PKGBUILD
	(cd packaging/aur/yoink-git && makepkg --printsrcinfo >/dev/null)
	actionlint
	for f in $(sed -n '/^USAGE ::/,/^`/p' src/main.odin | rg -o -- '--[a-z-]+' | rg -v '^--help$' | sort -u); do \
		rg -q -- "$f" README.md || { echo "missing $f in README.md" >&2; exit 1; }; \
		rg -q -- "$f" skills/yoink/SKILL.md || { echo "missing $f in skills/yoink/SKILL.md" >&2; exit 1; }; \
	done

test:
	mkdir -p build
	odin test src -out:build/yoink-test{{exe}} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

build profile="dev":
	mkdir -p build
	ver="${GITHUB_REF_NAME:-$(git describe --tags --always --dirty 2>/dev/null || echo dev)}"; \
	odin build src -define:VERSION="${ver#v}" -out:build/yoink{{exe}} {{ if profile == "dev" { "-debug" } else if profile == "release" { "-o:speed -no-bounds-check" } else { error("unsupported profile: " + profile) } }}

bundle: (build "release")
	./build/yoink{{exe}} --version >/dev/null
	./build/yoink{{exe}} --help >/dev/null
	mkdir -p build/release
	{{tar_cmd}} -cf "build/release/yoink-{{os()}}-{{pkg_arch}}.{{archive_ext}}" -C build "yoink{{exe}}" -C .. LICENSE
	ls -lh "build/release/yoink-{{os()}}-{{pkg_arch}}.{{archive_ext}}"

wasm profile="speed":
	odin build src -target:freestanding_wasm32 -no-entry-point -o:{{profile}} -no-bounds-check -out:wasm/yoink.wasm

test-wasm: wasm
	bun test wasm/yoink.test.js

dev *args: build
	./build/yoink{{exe}} {{args}}
