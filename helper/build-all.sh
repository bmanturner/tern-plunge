#!/usr/bin/env bash
# Builds release binaries of plunge-helper for every platform Plunge may ship to, into
# helper/target/dist/<target>/plunge-helper[.exe].
#
#   helper/build-all.sh               build every target below that this machine can build
#   helper/build-all.sh <target>...   build only the named targets
#
# This script never installs anything. When a Rust target or a cross linker is missing it prints
# what would be needed and skips that target.
#
# Targets:
#   aarch64-apple-darwin       VERIFIED (macOS arm64; the only platform tested).
#   x86_64-apple-darwin        UNVERIFIED (Intel Mac). Needs: rustup target add x86_64-apple-darwin.
#   x86_64-unknown-linux-gnu   UNVERIFIED. Native Linux build needs ALSA and udev headers
#                              (Debian: libasound2-dev libudev-dev, pkg-config). Cross builds also need
#                              x86_64-linux-gnu-gcc and a sysroot with those libraries.
#   aarch64-unknown-linux-gnu  UNVERIFIED. As above, with aarch64-linux-gnu-gcc.
#   x86_64-pc-windows-msvc     UNVERIFIED. Build on Windows with the MSVC toolchain.
#   x86_64-pc-windows-gnu      UNVERIFIED. Needs x86_64-w64-mingw32-gcc when cross building.
set -u

cd "$(dirname "$0")" || exit 1

ALL_TARGETS=(
  aarch64-apple-darwin
  x86_64-apple-darwin
  x86_64-unknown-linux-gnu
  aarch64-unknown-linux-gnu
  x86_64-pc-windows-msvc
  x86_64-pc-windows-gnu
)

if [ "$#" -gt 0 ]; then
  TARGETS=("$@")
else
  TARGETS=("${ALL_TARGETS[@]}")
fi

if ! command -v cargo >/dev/null 2>&1 || ! command -v rustc >/dev/null 2>&1; then
  echo "cargo and rustc are needed (https://rustup.rs); nothing built." >&2
  exit 1
fi

HOST="$(rustc -vV | sed -n 's/^host: //p')"
SYSROOT="$(rustc --print sysroot)"

# The standard library for a target is installed when its rustlib directory exists
# (works with and without rustup).
have_target() {
  [ -d "$SYSROOT/lib/rustlib/$1/lib" ]
}

# Env var cargo reads for a target's linker, e.g. CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER.
linker_var() {
  echo "CARGO_TARGET_$(echo "$1" | tr 'a-z-' 'A-Z_')_LINKER"
}

# Prints why a target cannot be built here, or nothing when it can.
missing() {
  local t="$1"
  if ! have_target "$t"; then
    echo "Rust target $t (rustup target add $t)"
    return
  fi
  [ "$t" = "$HOST" ] && return
  local var linker=""
  var="$(linker_var "$t")"
  case "$t" in
    *-apple-darwin)
      case "$HOST" in
        *-apple-darwin) return ;;
        *) echo "a macOS host (Apple SDK)"; return ;;
      esac
      ;;
    x86_64-unknown-linux-gnu) linker="x86_64-linux-gnu-gcc" ;;
    aarch64-unknown-linux-gnu) linker="aarch64-linux-gnu-gcc" ;;
    x86_64-pc-windows-gnu) linker="x86_64-w64-mingw32-gcc" ;;
    *-windows-msvc) echo "a Windows host with the MSVC build tools"; return ;;
  esac
  if [ -n "${!var:-}" ]; then
    return
  fi
  if [ -n "$linker" ] && ! command -v "$linker" >/dev/null 2>&1; then
    echo "cross linker $linker (or set $var), plus the target's ALSA/udev libraries for Linux"
  fi
}

built=0
failed=0
skipped=0
for t in "${TARGETS[@]}"; do
  need="$(missing "$t")"
  if [ -n "$need" ]; then
    echo "skip $t: needs $need"
    skipped=$((skipped + 1))
    continue
  fi
  echo "build $t"
  if cargo build --release --locked --target "$t"; then
    exe="plunge-helper"
    case "$t" in *windows*) exe="plunge-helper.exe" ;; esac
    mkdir -p "target/dist/$t"
    cp "target/$t/release/$exe" "target/dist/$t/$exe"
    echo "ok $t -> helper/target/dist/$t/$exe"
    built=$((built + 1))
  else
    echo "FAILED $t"
    failed=$((failed + 1))
  fi
done

echo "built $built, skipped $skipped, failed $failed"
[ "$failed" -eq 0 ]
