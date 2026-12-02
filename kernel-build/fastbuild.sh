#!/bin/bash
# SPDX-License-Identifier: GPL-2.0
# Optimized clang build of the myron (POCO F8 Ultra) kernel on an x86_64 PC
# or in GitHub Actions: ThinLTO + AutoFDO + Propeller + MLGO.
#
#   fastbuild.sh build              build into $OUT, results in $OUT/dist
#   fastbuild.sh afdo <perf.data>   perf data from the phone -> AutoFDO profile
#   fastbuild.sh propeller <perf.data>  -> Propeller profiles
#   fastbuild.sh collect-help       what to run on the phone to get perf.data
#   fastbuild.sh toolchain          build LLVM with the MLGO models (slow)
#   fastbuild.sh autofdo-tools      build create_llvm_prof (AutoFDO from SPE)
#   fastbuild.sh status             show what the next build would use
#   fastbuild.sh fetch-llvm [ver]   download a kernel.org LLVM (default newest)
#
# Compiler: the newest kernel.org LLVM (https://cdn.kernel.org/pub/tools/llvm,
# built by ClangBuiltLinux for kernel builds) is downloaded, signature
# checked, to $TOOLCHAIN_ROOT/llvm-<ver>-x86_64 and used, unless LLVM_BIN is
# set or an MLGO toolchain ($TOOLCHAIN_DIR) was built. That LLVM has no
# MLGO models and no llvm-profgen: profiles are converted with the system's
# llvm-profgen (apt install llvm).
#
# Profiles are taken from $PROFDIR when present:
#   kernel.afdo                         AutoFDO (sample PGO)
#   propeller_cc_profile.txt, propeller_ld_profile.txt   Propeller
# Profile workflow (the profiles must come from the same tree):
#   1. build                -> run on the phone, collect perf.data, afdo
#   2. build (with AutoFDO) -> run on the phone, collect perf.data, propeller
#   3. build (both)         -> final kernel
#
# BOLT cannot rewrite an arm64 kernel (llvm-bolt only handles x86_64
# vmlinux); Propeller is the in-tree equivalent (profile-guided basic
# block layout at link time) and is used instead.
#
# Environment:
#   LLVM_BIN   LLVM bin dir (default: $TOOLCHAIN_DIR/bin if built, else
#              the kernel.org LLVM)
#   LLVM_VERSION  kernel.org LLVM version (default: latest; offline: newest
#              one already downloaded)
#   LLVM_VERIFY 1|0  check the kernel.org signature with gpg (default 1)
#   TOOLCHAIN_ROOT  where toolchains are kept (default ~/toolchains)
#   OUT        build dir (default: <tree>/out-fast)
#   PROFDIR    profiles (default: kernel-build/profiles)
#   MLGO       auto|0|1  regalloc eviction model (default auto = if clang has it)
#   MLGO_INLINER 0|1     ML inliner; its released model optimizes for SIZE,
#              so it is off by default
#   MTUNE      -mtune value (default oryon-1 if clang knows it, "" = none)
#   JOBS       parallel jobs (default nproc)
#   TOOLCHAIN_DIR  where `toolchain` installs LLVM ($TOOLCHAIN_ROOT/llvm-mlgo)
#   LLVM_REF   LLVM tag for `toolchain` (default llvmorg-23.1.6)
#   TF_VERSION tensorflow used for the MLGO AOT models (default 2.16.2)
#   PERF       perf binary on the PC (reads perf.data)
#   PROPELLER_TOOL  generate_propeller_profiles from google/llvm-propeller
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
KSRC=${KSRC:-$(cd "$HERE/../kernel" && pwd)}
OUT=${OUT:-$KSRC/out-fast}
PROFDIR=${PROFDIR:-$HERE/profiles}
TOOLCHAIN_ROOT=${TOOLCHAIN_ROOT:-$HOME/toolchains}
TOOLCHAIN_DIR=${TOOLCHAIN_DIR:-$TOOLCHAIN_ROOT/llvm-mlgo}
LLVM_REF=${LLVM_REF:-llvmorg-23.1.6}
LLVM_VERSION=${LLVM_VERSION:-latest}
LLVM_VERIFY=${LLVM_VERIFY:-1}
KORG_LLVM=https://cdn.kernel.org/pub/tools/llvm/files
# Nathan Chancellor <nathan@kernel.org>, signs the kernel.org LLVM tarballs
KORG_LLVM_KEY=2437CB76E544CB6AB3D9DFD399739260CB6CB716
TF_VERSION=${TF_VERSION:-2.16.2}
JOBS=${JOBS:-$(nproc)}
MLGO=${MLGO:-auto}
MLGO_INLINER=${MLGO_INLINER:-0}
PROPELLER_TOOL=${PROPELLER_TOOL:-generate_propeller_profiles}
DTB=qcom/kaanapali-xiaomi-myron.dtb

die() { echo "fastbuild: $*" >&2; exit 1; }
log() { echo "== $*"; }

newest_local_llvm() {
	ls -d "$TOOLCHAIN_ROOT"/llvm-[0-9]*-x86_64 2>/dev/null | sort -V | tail -1
}

# Download and unpack kernel.org LLVM $1 (version or "latest"), print its dir.
fetch_llvm() {
	local ver=$1 dir tmp
	if [ "$ver" = latest ]; then
		ver=$(curl -fsSL --max-time 30 "$KORG_LLVM/" |
			grep -o 'llvm-[0-9][0-9.]*-x86_64\.tar\.xz' | sed 's/^llvm-//; s/-x86_64.*//' |
			sort -uV | tail -1) || true
		if [ -z "$ver" ]; then
			dir=$(newest_local_llvm)
			[ -n "$dir" ] || die "can't list $KORG_LLVM and no LLVM downloaded yet"
			echo "warning: offline, using $dir" >&2; echo "$dir"; return
		fi
	fi
	dir=$TOOLCHAIN_ROOT/llvm-$ver-x86_64
	if [ -x "$dir/bin/clang" ]; then echo "$dir"; return; fi
	log "downloading kernel.org LLVM $ver" >&2
	mkdir -p "$TOOLCHAIN_ROOT"
	tmp=$(mktemp -d "$TOOLCHAIN_ROOT/.dl.XXXXXX")
	curl -fsSL --retry 3 -o "$tmp/llvm.tar.xz" "$KORG_LLVM/llvm-$ver-x86_64.tar.xz" >&2
	if [ "$LLVM_VERIFY" = 1 ]; then
		command -v gpg >/dev/null || { rm -rf "$tmp"; die "gpg is needed to check the LLVM signature (or LLVM_VERIFY=0)"; }
		curl -fsSL --retry 3 -o "$tmp/llvm.tar.sign" "$KORG_LLVM/llvm-$ver-x86_64.tar.sign"
		mkdir -m700 "$tmp/gnupg"
		# the key comes from kernel.org WKD and must be the pinned one
		GNUPGHOME=$tmp/gnupg gpg -q --auto-key-locate clear,wkd --locate-keys nathan@kernel.org >/dev/null 2>&1 ||
			{ rm -rf "$tmp"; die "can't fetch the kernel.org LLVM signing key"; }
		if ! xz -dc "$tmp/llvm.tar.xz" |
			GNUPGHOME=$tmp/gnupg gpg --status-fd 1 --verify "$tmp/llvm.tar.sign" - 2>/dev/null |
			grep -q "^\[GNUPG:\] VALIDSIG .* $KORG_LLVM_KEY\$"; then
			rm -rf "$tmp"; die "bad signature on llvm-$ver-x86_64.tar.xz"
		fi
		echo "signature OK ($KORG_LLVM_KEY)" >&2
	fi
	tar -C "$tmp" -xJf "$tmp/llvm.tar.xz"
	[ -x "$tmp/llvm-$ver-x86_64/bin/clang" ] || { rm -rf "$tmp"; die "unexpected tarball layout"; }
	mv "$tmp/llvm-$ver-x86_64" "$dir"
	rm -rf "$tmp"
	echo "$dir"
}

select_llvm() {
	if [ -z "${LLVM_BIN:-}" ]; then
		if [ -x "$TOOLCHAIN_DIR/bin/clang" ]; then LLVM_BIN=$TOOLCHAIN_DIR/bin
		else LLVM_BIN=$(fetch_llvm "$LLVM_VERSION")/bin; fi
	fi
	CLANG=$LLVM_BIN/clang
}

# llvm-profgen: from LLVM_BIN, else the newest system LLVM
find_profgen() {
	local p
	for p in "$LLVM_BIN/llvm-profgen" $(ls -d /usr/lib/llvm-*/bin/llvm-profgen 2>/dev/null | sort -rV) \
		"$(command -v llvm-profgen || true)"; do
		[ -x "$p" ] && { echo "$p"; return; }
	done
	die "llvm-profgen not found (sudo apt install llvm)"
}

# can clang compile for arm64 with these extra flags?
cc_ok() {
	echo 'int f(int a){return a*3;}' |
		"$CLANG" --target=aarch64-linux-gnu -O2 -x c -c - -o /dev/null "$@" 2>/dev/null
}

check_toolchain() {
	[ -x "$CLANG" ] || die "no clang in $LLVM_BIN"
	local v
	v=$("$CLANG" -dumpversion); v=${v%%.*}
	[ "$v" -ge 17 ] || die "clang $v is too old: AutoFDO needs >= 17"
	for t in ld.lld llvm-ar llvm-nm llvm-objcopy; do
		[ -x "$LLVM_BIN/$t" ] || die "missing $LLVM_BIN/$t"
	done
}

# Sets MAKEARGS and KCFLAGS_EXTRA for the chosen features.
setup_flags() {
	local ld="$LLVM_BIN/ld.lld" mllvm=()
	KCFLAGS_EXTRA=""
	MLGO_USED=none
	if [ "$MLGO" != 0 ] && cc_ok -mllvm -regalloc-enable-advisor=release; then
		mllvm+=(-regalloc-enable-advisor=release); MLGO_USED=regalloc
	elif [ "$MLGO" = 1 ]; then
		die "MLGO=1 but $CLANG has no release regalloc model (run: $0 toolchain)"
	fi
	if [ "$MLGO_INLINER" = 1 ]; then
		cc_ok -mllvm -enable-ml-inliner=release || die "$CLANG has no release inliner model"
		mllvm+=(-enable-ml-inliner=release); MLGO_USED="$MLGO_USED+inliner"
	fi
	# ThinLTO runs inlining and codegen in the linker: give it the flags too
	for o in "${mllvm[@]}"; do
		KCFLAGS_EXTRA+=" -mllvm $o"
		ld+=" --mllvm=$o"
	done
	if [ -z "${MTUNE+x}" ]; then
		MTUNE=""; cc_ok -mtune=oryon-1 && MTUNE=oryon-1
	fi
	[ -n "$MTUNE" ] && KCFLAGS_EXTRA+=" -mtune=$MTUNE"

	LD_CMD=$ld
	MAKEARGS=(-C "$KSRC" O="$OUT" ARCH=arm64 LLVM="$LLVM_BIN/" LD="$ld" -j"$JOBS")
	AFDO_PROF=""; PROP_PREFIX=""
	[ -s "$PROFDIR/kernel.afdo" ] && AFDO_PROF=$PROFDIR/kernel.afdo
	[ -s "$PROFDIR/propeller_cc_profile.txt" ] && [ -s "$PROFDIR/propeller_ld_profile.txt" ] &&
		PROP_PREFIX=$PROFDIR/propeller
	[ -n "$AFDO_PROF" ] && MAKEARGS+=(CLANG_AUTOFDO_PROFILE="$AFDO_PROF")
	[ -n "$PROP_PREFIX" ] && MAKEARGS+=(CLANG_PROPELLER_PROFILE_PREFIX="$PROP_PREFIX")
	MAKEARGS+=(KCFLAGS="${KCFLAGS:-}$KCFLAGS_EXTRA")
}

show_status() {
	echo "clang:     $("$CLANG" --version | head -1) ($LLVM_BIN)"
	echo "out:       $OUT"
	echo "MLGO:      $MLGO_USED"
	echo "mtune:     ${MTUNE:-none}"
	echo "AutoFDO:   ${AFDO_PROF:-no profile (instrumented build for collection)}"
	echo "Propeller: ${PROP_PREFIX:-no profile (labels only, for collection)}"
	if [ -f "$OUT/.config" ]; then
		for c in LTO_CLANG_THIN AUTOFDO_CLANG PROPELLER_CLANG; do
			printf '%-16s %s\n' "$c:" "$(grep -q "^CONFIG_$c=y" "$OUT/.config" && echo y || echo n)"
		done
	fi
}

do_build() {
	check_toolchain
	setup_flags
	show_status
	mkdir -p "$OUT"
	log "config"
	make "${MAKEARGS[@]}" defconfig kaanapali.config >/dev/null
	"$KSRC/scripts/kconfig/merge_config.sh" -m -O "$OUT" "$OUT/.config" "$HERE/fast.config" >/dev/null
	make "${MAKEARGS[@]}" olddefconfig >/dev/null
	grep -q '^CONFIG_LTO_CLANG_THIN=y' "$OUT/.config" || die "ThinLTO got disabled by Kconfig (see $OUT/.config)"
	grep -q '^CONFIG_AUTOFDO_CLANG=y' "$OUT/.config" || die "AutoFDO got disabled by Kconfig"
	if ! grep -q '^CONFIG_PROPELLER_CLANG=y' "$OUT/.config"; then
		[ -n "$PROP_PREFIX" ] && die "Propeller profile present but $CLANG can't do Propeller for arm64"
		echo "warning: this clang can't do Propeller (-fbasic-block-sections) for arm64, building without it"
	fi
	log "build"
	make "${MAKEARGS[@]}" vmlinuz.efi modules dtbs
	log "dist"
	local dist=$OUT/dist rel
	rel=$(cat "$OUT/include/config/kernel.release")
	rm -rf "$dist"; mkdir -p "$dist"
	make "${MAKEARGS[@]}" INSTALL_MOD_PATH="$dist/mod" INSTALL_MOD_STRIP=1 modules_install >/dev/null
	rm -f "$dist/mod/lib/modules/$rel/build" "$dist/mod/lib/modules/$rel/source"
	tar -C "$dist/mod/lib" --owner=0 --group=0 --transform 's,^modules,usr/lib/modules,' \
		-czf "$dist/modules-$rel.tar.gz" modules
	rm -rf "$dist/mod"
	cp "$OUT/arch/arm64/boot/vmlinuz.efi" "$OUT/arch/arm64/boot/dts/$DTB" "$dist/"
	cp "$OUT/.config" "$dist/config"
	# vmlinux (with -gmlt) is needed to turn perf data into profiles
	xz -T0 -1 -c "$OUT/vmlinux" > "$dist/vmlinux.xz"
	{ show_status; echo "release:   $rel"; echo "tree:      $(git -C "$KSRC" describe --always --dirty 2>/dev/null)"; } > "$dist/BUILDINFO"
	# deploy-kernel.sh reads this to run modules_install with the same tools
	printf 'MAKEVARS=(%q %q %q)\n' ARCH=arm64 "LLVM=$LLVM_BIN/" "LD=$LD_CMD" > "$OUT/fastbuild.env"
	(cd "$dist" && sha256sum vmlinuz.efi "$(basename $DTB)" modules-*.tar.gz > SHA256SUMS)
	ls -l "$dist"
}

check_kind() {
	case $1 in
	unreadable) die "perf can't read the perf data file" ;;
	etm) die "raw ETM data: run 'perf inject --itrace=i500009il' on the phone first" ;;
	plain) die "perf data has no branch records (needs perf record -b with BRBE, or SPE)" ;;
	esac
}

need_vmlinux() {
	[ -f "$OUT/vmlinux" ] || die "no $OUT/vmlinux: profiles must be made with the vmlinux of the kernel that ran"
	command -v "${PERF:-perf}" >/dev/null || die "perf is needed on the PC to read perf.data (sudo apt install linux-tools-generic, or set PERF)"
}

perf_kind() {
	local ev
	ev=$("${PERF:-perf}" evlist -i "$1" 2>/dev/null)
	[ -n "$ev" ] || { echo unreadable; return; }
	case $ev in
	*arm_spe*) echo spe ;;
	*cs_etm*) echo etm ;;
	*) if "${PERF:-perf}" report -i "$1" --header-only 2>/dev/null | grep -q 'branch_stack\|BRANCH_STACK'; then
		echo brstack; else echo plain; fi ;;
	esac
}

do_afdo() {
	local data=${1:?usage: $0 afdo <perf.data>} kind
	need_vmlinux; mkdir -p "$PROFDIR"
	kind=$(perf_kind "$data")
	check_kind "$kind"
	log "AutoFDO from $kind samples"
	case $kind in
	brstack)
		PATH=$(dirname "$(command -v "${PERF:-perf}")"):$PATH "$(find_profgen)" --kernel \
			--binary="$OUT/vmlinux" --perfdata="$data" -o "$PROFDIR/kernel.afdo" ;;
	spe)
		command -v create_llvm_prof >/dev/null || die "SPE needs create_llvm_prof ($0 autofdo-tools)"
		create_llvm_prof --binary="$OUT/vmlinux" --profile="$data" --profiler=perf_spe \
			--format=extbinary --out="$PROFDIR/kernel.afdo" ;;
	esac
	ls -l "$PROFDIR/kernel.afdo"
}

do_propeller() {
	local data=${1:?usage: $0 propeller <perf.data>} kind extra=()
	need_vmlinux; mkdir -p "$PROFDIR"
	grep -q '^CONFIG_PROPELLER_CLANG=y' "$OUT/.config" || die "the kernel in $OUT was built without Propeller labels"
	command -v "$PROPELLER_TOOL" >/dev/null ||
		die "needs $PROPELLER_TOOL from https://github.com/google/llvm-propeller (bazel build), or set PROPELLER_TOOL"
	kind=$(perf_kind "$data")
	check_kind "$kind"
	[ "$kind" = spe ] && extra=(--profiler=perf_spe)
	"$PROPELLER_TOOL" --binary="$OUT/vmlinux" --profile="$data" --format=propeller \
		--propeller_output_module_name "${extra[@]}" \
		--out="$PROFDIR/propeller_cc_profile.txt" \
		--propeller_symorder="$PROFDIR/propeller_ld_profile.txt"
	ls -l "$PROFDIR"/propeller_*
}

collect_help() {
	cat <<'EOF'
On the phone, as root, with the kernel built by "fastbuild.sh build" running
(perf from Debian: apt install linux-perf). Find out what the CPU offers:

  ls /sys/bus/event_source/devices/        # arm_spe_0 -> SPE
  perf record -e cycles:k -b -a -o /tmp/t.data -- sleep 1   # works -> BRBE

Then record while doing the things the kernel should be fast at
(GNOME, browser, games, I/O ...), 2-5 minutes:

  BRBE: perf record -e cycles:k -a -N -b -c 500009 -o /root/perf.data -- sleep 180
  SPE:  perf record -e 'arm_spe_0/branch_filter=1,load_filter=0,store_filter=0/' \
            -a -N -c 10007 --no-switch-events -o /root/perf.data -- sleep 180

Copy /root/perf.data to the PC and run "fastbuild.sh afdo perf.data"
(first round) or "fastbuild.sh propeller perf.data" (second round).
Without BRBE or SPE no usable profile can be collected (CoreSight ETM is not
described in the myron DT yet); ThinLTO + MLGO still apply.
EOF
}

do_toolchain() {
	local w=${TOOLCHAIN_WORK:-$HOME/toolchains/work} tf
	command -v cmake >/dev/null && command -v ninja >/dev/null ||
		die "needs cmake ninja-build python3-venv (sudo apt install cmake ninja-build python3-venv)"
	mkdir -p "$w"
	if [ ! -d "$w/llvm-project" ]; then
		git clone --depth 1 -b "$LLVM_REF" https://github.com/llvm/llvm-project "$w/llvm-project"
	fi
	if [ ! -x "$w/venv/bin/python" ]; then
		python3 -m venv "$w/venv"
		"$w/venv/bin/pip" install -q "tensorflow==$TF_VERSION"
	fi
	tf=$("$w/venv/bin/python" -c 'import os, tensorflow; print(os.path.dirname(tensorflow.__file__))')
	log "LLVM $LLVM_REF with MLGO models -> $TOOLCHAIN_DIR"
	# The release regalloc model is trained for speed, the inliner one for size.
	PATH=$w/venv/bin:$PATH cmake -S "$w/llvm-project/llvm" -B "$w/build" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$TOOLCHAIN_DIR" \
		-DLLVM_ENABLE_PROJECTS="clang;lld" -DLLVM_TARGETS_TO_BUILD="AArch64;X86" \
		-DLLVM_ENABLE_ASSERTIONS=OFF -DLLVM_INCLUDE_TESTS=OFF -DLLVM_INCLUDE_BENCHMARKS=OFF \
		-DLLVM_PARALLEL_LINK_JOBS="${LINK_JOBS:-2}" \
		-DTENSORFLOW_AOT_PATH="$tf" \
		-DLLVM_RAEVICT_MODEL_PATH=download -DLLVM_INLINER_MODEL_PATH=download
	ninja -C "$w/build" -j"$JOBS" install
	LLVM_BIN=$TOOLCHAIN_DIR/bin CLANG=$TOOLCHAIN_DIR/bin/clang
	cc_ok -mllvm -regalloc-enable-advisor=release || die "built clang has no regalloc model"
	log "done: $TOOLCHAIN_DIR/bin (used automatically by build)"
}

do_autofdo_tools() {
	local w=${TOOLCHAIN_WORK:-$HOME/toolchains/work}
	mkdir -p "$w"
	[ -d "$w/autofdo" ] || git clone --recursive --depth 1 https://github.com/google/autofdo "$w/autofdo"
	[ -d "$w/llvm-main" ] || git clone --depth 1 https://github.com/llvm/llvm-project "$w/llvm-main"
	cmake -S "$w/autofdo" -B "$w/autofdo-build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
		-DLLVM_PATH="$w/llvm-main/llvm" -DCMAKE_C_COMPILER="$CLANG" -DCMAKE_CXX_COMPILER="$CLANG++"
	ninja -C "$w/autofdo-build" -j"$JOBS" create_llvm_prof
	install -Dm755 "$w/autofdo-build/create_llvm_prof" "$TOOLCHAIN_DIR/bin/create_llvm_prof"
	log "done: $TOOLCHAIN_DIR/bin/create_llvm_prof (put it in PATH)"
}

case ${1:-} in
build) select_llvm; do_build ;;
afdo) select_llvm; do_afdo "${2:-}" ;;
propeller) select_llvm; do_propeller "${2:-}" ;;
collect-help) collect_help ;;
toolchain) do_toolchain ;;
autofdo-tools) select_llvm; do_autofdo_tools ;;
status) select_llvm; check_toolchain; setup_flags; show_status ;;
fetch-llvm) fetch_llvm "${2:-$LLVM_VERSION}" ;;
*) sed -n '2,/^set -e/p' "$0" | grep '^#' | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
