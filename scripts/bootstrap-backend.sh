#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
mkdir -p .tools/sources
cd .tools/sources
fetch() {
  local url="$1" archive="$2" checksum="$3"
  [[ -f "$archive" ]] || curl --fail --location --retry 2 "$url" -o "$archive"
  echo "$checksum  $archive" | shasum -a 256 --check
  tar -xzf "$archive"
}
fetch https://github.com/libevent/libevent/releases/download/release-2.1.12-stable/libevent-2.1.12-stable.tar.gz libevent.tar.gz 92e6de1be9ec176428fd2367677e61ceffc2ee1cb119035037a27d346b0403bb
fetch https://github.com/JuliaStrings/utf8proc/archive/refs/tags/v2.10.0.tar.gz utf8proc.tar.gz 6f4f1b639daa6dca9f80bc5db1233e9cbaa31a67790887106160b33ef743f136
fetch https://github.com/tmux/tmux/releases/download/3.5a/tmux-3.5a.tar.gz tmux.tar.gz 16216bd0877170dfcc64157085ba9013610b12b082548c7c9542cc0103198951
cd libevent-2.1.12-stable
./configure --prefix="$root/.tools" --disable-openssl --disable-shared --enable-static --disable-samples --disable-libevent-regress
make -j6
make install
cd ../utf8proc-2.10.0
make -j6 libutf8proc.a
cd ../tmux-3.5a
LIBEVENT_CFLAGS="-I$root/.tools/include" LIBEVENT_LIBS="$root/.tools/lib/libevent.a" \
LIBUTF8PROC_CFLAGS="-I$root/.tools/sources/utf8proc-2.10.0" LIBUTF8PROC_LIBS="$root/.tools/sources/utf8proc-2.10.0/libutf8proc.a" \
./configure --prefix="$root/.tools" --enable-utf8proc
make -j6
make install
"$root/.tools/bin/tmux" -V
