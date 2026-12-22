#!/bin/sh
# Build the vjvm C-ABI shared library consumed by go/vjvm (and any other
# ctypes/cgo embedder). Run from the repository root or via capi/build.sh.
cd "$(dirname "$0")/.." || exit 1
mkdir -p bin
v -enable-globals -gc none -shared -prod -o bin/libvjvm_capi.so capi/capi.v || exit 1
echo 'built bin/libvjvm_capi.so'
