set shell := ["bash", "-euo", "pipefail", "-c"]

exe := if os() == "windows" { ".exe" } else { "" }
pkg_arch := if arch() == "x86_64" { "x64" } else if arch() == "aarch64" { "arm64" } else { error("unsupported arch: " + arch()) }
archive_ext := if os() == "windows" { "zip" } else { "tar.zst" }
tar_cmd := if os() == "windows" { '"$(cygpath -u -S)/tar.exe" -a' } else { "tar --zstd" }

default:
    @just --list

fmt:
    odinfmt -w .
    shfmt -w scripts
    bun fmt .github

check:
    odin check src -vet -vet-cast -strict-style
    odin check src -vet -vet-cast -strict-style -target:darwin_arm64
    odin check src -vet -vet-cast -strict-style -target:windows_amd64
    if command -v shellcheck >/dev/null 2>&1; then shellcheck scripts/*.sh; fi

check-packaging:
    shellcheck scripts/*.sh
    shellcheck -s bash -e SC2034,SC2154,SC2164 packaging/aur/yoink-git/PKGBUILD
    (cd packaging/aur/yoink-git && makepkg --printsrcinfo >/dev/null)
    actionlint

test:
    mkdir -p build
    odin test src -out:build/yoink-test{{exe}} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true

build profile="dev":
    mkdir -p build
    odin build src -out:build/yoink{{exe}} {{ if profile == "dev" { "-debug" } else if profile == "release" { "-o:speed -no-bounds-check" } else { error("unsupported profile: " + profile) } }}

bundle: (build "release")
    ./build/yoink{{exe}} --help >/dev/null
    mkdir -p build/release
    {{tar_cmd}} -cf "build/release/yoink-{{os()}}-{{pkg_arch}}.{{archive_ext}}" -C build "yoink{{exe}}" -C .. LICENSE
    ls -lh "build/release/yoink-{{os()}}-{{pkg_arch}}.{{archive_ext}}"

dev *args: build
    ./build/yoink{{exe}} {{args}}
