#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <prefix>" >&2
  exit 1
fi

url="https://github.com/madler/zlib/releases/download/v1.3.1/zlib-1.3.1.tar.gz"
want_sha256="9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23"
prefix=$1

mkdir -p "$prefix"
prefix=$(cd "$prefix" && pwd)

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

tarball="$tmp/zlib-1.3.1.tar.gz"
curl -fsSL "$url" -o "$tarball"

if [ "$(uname -s)" = "Darwin" ]; then
  got_sha256=$(shasum -a 256 "$tarball" | awk '{print $1}')
else
  got_sha256=$(sha256sum "$tarball" | awk '{print $1}')
fi

if [ "$got_sha256" != "$want_sha256" ]; then
  echo "zlib-1.3.1.tar.gz sha256 mismatch: got $got_sha256, want $want_sha256" >&2
  exit 1
fi

tar -xzf "$tarball" -C "$tmp"
cd "$tmp/zlib-1.3.1"
./configure --static --prefix="$prefix"
make install
echo "$prefix/lib/libz.a"
