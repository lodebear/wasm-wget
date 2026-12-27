#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk 35}"
WASI_TARGET=wasm32-wasip2
SYSROOT="${WASI_SYSROOT:-$ROOT/../wasi-libc/sysroot-wasip2}"
BUILD_DIR="${WGET_BUILD_DIR:-$ROOT/build-wasip2}"

if [[ ! -d "${SYSROOT}" ]]; then
  echo "Sysroot not found at ${SYSROOT}. Build wasi-libc first."
  exit 1
fi

if [[ ! -f "${SYSROOT}/lib/${WASI_TARGET}/libssl.a" ]] || [[ ! -f "${SYSROOT}/lib/${WASI_TARGET}/libcrypto.a" ]]; then
  echo "OpenSSL libs not found in ${SYSROOT}/lib/${WASI_TARGET}."
  echo "Build lodebear/openssl-wasm and run ../wasi-libc/install-openssl-wasm.sh."
  exit 1
fi

CC="${WASI_SDK_PATH}/bin/clang --target=${WASI_TARGET} --sysroot=${SYSROOT}"
AR="${WASI_SDK_PATH}/bin/llvm-ar"
RANLIB="${WASI_SDK_PATH}/bin/llvm-ranlib"
STRIP="${WASI_SDK_PATH}/bin/llvm-strip"

CFLAGS="${CFLAGS:--O2} -ffile-prefix-map=$ROOT=/src/wget -ffile-prefix-map=$SYSROOT=/sysroot -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS -D_WASI_EMULATED_GETPID"
CPPFLAGS="${CPPFLAGS:-} -D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_PROCESS_CLOCKS -D_WASI_EMULATED_GETPID -I${SYSROOT}/include -I${SYSROOT}/include/${WASI_TARGET}"
LDFLAGS="${LDFLAGS:-} -L${SYSROOT}/lib/${WASI_TARGET} -lwasi-emulated-signal -lwasi-emulated-process-clocks -lwasi-emulated-getpid"
PKG_CONFIG="${PKG_CONFIG:-$(command -v pkg-config || echo /usr/bin/pkg-config)}"
PKG_CONFIG_LIBDIR="${PKG_CONFIG_LIBDIR:-/nonexistent}"
PKG_CONFIG_PATH="${PKG_CONFIG_PATH:-}"

export CC AR RANLIB STRIP CFLAGS CPPFLAGS LDFLAGS PKG_CONFIG PKG_CONFIG_LIBDIR PKG_CONFIG_PATH

mkdir -p "${BUILD_DIR}"

cd "${ROOT}"
if [[ ! -f configure ]]; then
  if [[ ! -f gnulib/gnulib-tool ]]; then
    git submodule update --init gnulib
  fi
  ./bootstrap --no-git --gnulib-srcdir=gnulib --skip-po
fi

cd "${BUILD_DIR}"
# Cross configure guesses int for gnulib's getgroups stub. WASI uses gid_t.
ac_cv_type_getgroups=gid_t \
"${ROOT}/configure" \
  --host="${WASI_TARGET}" \
  --build="$("${ROOT}/build-aux/config.guess")" \
  --disable-nls \
  --with-ssl=openssl \
  --with-libssl-prefix="${SYSROOT}" \
  --without-zlib \
  --without-libpsl \
  --disable-pcre \
  --disable-pcre2 \
  --disable-iri \
  --disable-opie

# No child processes on WASI. Skip gnulib's unused fork/wait helpers and
# Windows sigaction replacement. The remaining library uses signal().
make -C lib -j"${JOBS:-8}" \
  'libgnu_a_OBJECTS=$(filter-out libgnu_a-spawn%.o libgnu_a-wait-process.o libgnu_a-sigaction.o,$(am_libgnu_a_OBJECTS))'

# --version includes literal compiler commands outside clang's prefix map.
make -C src version.c
SDK="$WASI_SDK_PATH" SOURCE="$ROOT" SYSROOT="$SYSROOT" perl -pi -e '
  s/\Q$ENV{SDK}\E/\/wasi-sdk/g;
  s/\Q$ENV{SYSROOT}\E/\/sysroot/g;
  s/\Q$ENV{SOURCE}\E/\/src\/wget/g;
' src/version.c
make -C "${BUILD_DIR}/src" -j"${JOBS:-8}"

echo "Built ${WASI_TARGET} wget component in ${BUILD_DIR}/src/wget"
