#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/build/remote"
mkdir -p "$out"
cd "$root/remote"

go vet ./...
go test ./...
go build -trimpath -o "$out/explorer-files" .
for arch in amd64 arm64; do
    CGO_ENABLED=0 GOOS=linux GOARCH="$arch" go build -trimpath -o "$out/explorer-files-linux-$arch" .
done

cd "$out"
if command -v sha256sum >/dev/null; then
    sha256sum explorer-files-linux-{amd64,arm64} > SHA256SUMS
else
    shasum -a 256 explorer-files-linux-{amd64,arm64} > SHA256SUMS
fi
printf 'Linux binaries and checksums are in %s\n' "$out"
