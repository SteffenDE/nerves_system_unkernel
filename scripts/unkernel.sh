#!/usr/bin/env bash
# SPDX-FileCopyrightText: None
# SPDX-License-Identifier: CC0-1.0
#
# Build unkernel (the `unkernel` submodule plus unkernel-patches/) and keep
# the system pinned to the result.
#
#   scripts/unkernel.sh key            print the build key of this tree
#   scripts/unkernel.sh check          fail unless unkernel.lock matches the tree
#   scripts/unkernel.sh lock           pin this tree: write unkernel.lock and point
#                                      the npm dependencies at its SDK tarball
#                                      (the release must exist; see below)
#   scripts/unkernel.sh build OUT      build here (needs clang 22, Zig 0.16, Node 24, pnpm)
#   scripts/unkernel.sh docker-build OUT
#                                      the same in scripts/unkernel.Dockerfile
#
# The build key is the submodule commit (12 hex digits) and a hash of
# unkernel-patches/, this script and the Dockerfile: `<commit>-<hash>`.
# `build` writes to OUT:
#
#   unkernel-<key>.wasm      the kernel bundle (UP kernel, the patch to the SMP
#                            kernel, base initramfs with kwbox, command line);
#                            package/unkernel strips it
#   unkernel-sdk-<key>.tgz   the JavaScript SDK built from the same commit
#                            (npm pack), version 0.2.0-nerves.<key>
#
# CI publishes both as the GitHub release `unkernel-<key>`. The kernel and
# the SDK must come from the same commit: the kernel imports host functions
# from the SDK.
#
# Patches: unkernel-patches/*.patch are applied with `git am` in order.
# unkernel-patches/nerves.config is the extra kernel config (KW_EXTRA_CONFIG,
# added by patch 0001). UNKERNEL_WORK sets the work directory (default
# .unkernel-work in the repository); its vendor/ keeps unkernel's toolchain
# and kernel trees between builds.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
sub="$repo/unkernel"
patches="$repo/unkernel-patches"
lockfile="$repo/unkernel.lock"
releases="https://github.com/SteffenDE/nerves_system_unkernel/releases/download"
image="nerves-unkernel/unkernel-build"

# The submodule's checked-out commit, else the one the parent tree pins.
# (Without unkernel/.git, `git -C unkernel` would find the parent repository.)
commit() {
	if [ -e "$sub/.git" ]; then
		git -C "$sub" rev-parse HEAD
	else
		git -C "$repo" ls-tree HEAD unkernel | awk '{print $3}'
	fi
}

inputs_hash() {
	(
		cd "$repo"
		for f in unkernel-patches/* scripts/unkernel.sh scripts/unkernel.Dockerfile; do
			printf '%s\n' "$f"
			cat "$f"
		done
	) | sha256sum | cut -c1-8
}

key() { printf '%s-%s\n' "$(commit | cut -c1-12)" "$(inputs_hash)"; }

locked() { sed -n "s/^$1=//p" "$lockfile" 2>/dev/null; }

cmd_check() {
	local want have
	want="$(key)"
	have="$(locked key)"
	if [ "$want" != "$have" ]; then
		echo "unkernel.lock pins '${have:-nothing}', but this tree builds '$want'." >&2
		echo "Let CI publish the release unkernel-$want, then run scripts/unkernel.sh lock." >&2
		exit 1
	fi
	echo "unkernel.lock matches: $want"
}

cmd_lock() {
	local k url
	k="$(key)"
	url="$releases/unkernel-$k/unkernel-sdk-$k.tgz"
	if ! curl -fsIL -o /dev/null "$url"; then
		echo "No release asset at $url. Let CI build and publish unkernel-$k first." >&2
		exit 1
	fi
	local sha
	sha="$(curl -fsSL "$releases/unkernel-$k/unkernel-$k.wasm" | sha256sum | cut -d' ' -f1)"
	printf 'commit=%s\nkey=%s\nwasm_sha256=%s\n' "$(commit)" "$k" "$sha" > "$lockfile"
	for dir in priv/host example-gallery; do
		(cd "$repo/$dir" && npm pkg set "dependencies.unkernel=$url" && npm install --no-audit --no-fund >/dev/null)
	done
	echo "Pinned unkernel $k in unkernel.lock, priv/host and example-gallery."
}

cmd_build() {
	local out k work src assets version
	out="$(realpath -m "$1")"
	k="$(key)"
	work="${UNKERNEL_WORK:-$repo/.unkernel-work}"
	src="$work/src"
	mkdir -p "$out" "$work/vendor"

	# A fresh tree at the submodule commit with our patches; vendor/ persists.
	rm -rf "$src"
	git clone -q --no-checkout "$sub" "$src"
	git -C "$src" checkout -q --detach "$(commit)"
	git -C "$src" -c user.name=nerves_system_unkernel -c user.email=nerves@invalid \
		am -q "$patches"/*.patch
	ln -s "$work/vendor" "$src/vendor"

	cd "$src"
	# Baseline CPU, as unkernel's release workflow does (no host-specific
	# code), once plain for the UP kernel and once with atomics for the SMP one.
	zig build -Dkwemu-jit=true -Dcpu=baseline
	zig build -Dkwemu-jit=true -Dkwemu-atomics=true -Dcpu=baseline --prefix "$src/zig-out-smp"
	# KW_SMP=1: the bundle must carry the patch from the UP to the SMP kernel.
	export KWEMU="$src/zig-out/lib/libkwemu.a" KWEMU_SMP="$src/zig-out-smp/lib/libkwemu.a" \
		KW_SMP=1 KW_EXTRA_CONFIG="$patches/nerves.config"
	# unkernel's build.sh never re-applies the kernel patch series to an
	# existing tree, so drop the tree and the kernel outputs when the series,
	# the kernel base or our config changed. The toolchain stays: wasm-ld is
	# vendor/build/lld22/bin/lld (linked from vendor/toolchain/bin).
	local stamp
	stamp="$(cat kernel/build.sh kernel/patches/linux/*.patch "$KW_EXTRA_CONFIG" | sha256sum | cut -c1-16)"
	if [ "$(cat vendor/.nerves-tree 2>/dev/null)" != "$stamp" ]; then
		rm -rf vendor/src/linux-wasm-kernel vendor/build/kernel vendor/build/kernel-smp \
			vendor/build/initramfs vendor/build/bundle
		echo "$stamp" > vendor/.nerves-tree
	fi
	kernel/build.sh kernel
	kernel/build.sh smp
	kernel/build.sh base
	cp vendor/build/bundle/unkernel.wasm "$out/unkernel-$k.wasm"

	# The SDK, with the host-side GL and Vulkan assets of a released package.
	assets="$work/host-assets"
	rm -rf "$assets" && mkdir -p "$assets"
	(cd "$assets" && npm pack -q "$(grep -v '^#' "$patches/host-assets" | head -1)" >/dev/null && tar -xzf unkernel-*.tgz)
	version="0.2.0-nerves.$k"
	pnpm install --frozen-lockfile
	npm pkg set version="$version"
	UNKERNEL_GL="$assets/package/dist" UNKERNEL_VK="$assets/package/dist/kwvk-naga.wasm" pnpm build
	cmp dist/unkernel.wasm "$out/unkernel-$k.wasm"
	npm pack -q --pack-destination "$out" >/dev/null
	mv "$out/unkernel-$version.tgz" "$out/unkernel-sdk-$k.tgz"
	echo "Built unkernel $k in $out"
}

cmd_docker_build() {
	local out docker="${DOCKER:-docker}"
	out="$(realpath -m "$1")"
	mkdir -p "$out" "${UNKERNEL_WORK:-$repo/.unkernel-work}/home"
	"$docker" build -q -t "$image" -f "$repo/scripts/unkernel.Dockerfile" "$repo/scripts" >/dev/null
	"$docker" run --rm -u "$(id -u):$(id -g)" \
		-e HOME="${UNKERNEL_WORK:-$repo/.unkernel-work}/home" -e UNKERNEL_WORK \
		-v "$repo:$repo" -v "$out:$out" -w "$repo" \
		"$image" scripts/unkernel.sh build "$out"
}

case "${1:-}" in
key) key ;;
check) cmd_check ;;
lock) cmd_lock ;;
build) cmd_build "${2:?usage: unkernel.sh build OUT}" ;;
docker-build) cmd_docker_build "${2:?usage: unkernel.sh docker-build OUT}" ;;
*) sed -n '6,16p' "$0" >&2; exit 2 ;;
esac
