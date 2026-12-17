#!/usr/bin/env bash
set -euo pipefail

version="${1:?release version required}"
sha_x86_64="${2:?x86_64 sha256 required}"
sha_aarch64="${3:?aarch64 sha256 required}"
out="${4:?output directory required}"

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
	echo "expected a stable semver version (e.g. 0.1.0)" >&2
	exit 1
}

mkdir -p "$out/yoink-bin" "$out/yoink-git"
sed -e "s/@VERSION@/$version/g" \
	-e "s/@SHA256_X86_64@/$sha_x86_64/g" \
	-e "s/@SHA256_AARCH64@/$sha_aarch64/g" \
	packaging/aur/yoink-bin/PKGBUILD.in >"$out/yoink-bin/PKGBUILD"
cp packaging/aur/yoink-git/PKGBUILD "$out/yoink-git/PKGBUILD"

for pkg in yoink-bin yoink-git; do
	(cd "$out/$pkg" && makepkg --printsrcinfo >.SRCINFO)
done
