#!/usr/bin/env bash
# Installs the Node.js LTS release that the frontend build needs, unless a
# suitable version is present. Debian 12 and Ubuntu only ship older ones.

set -euo pipefail

NODE_VERSION="v24.24.0"
PREFIX="${NODE_PREFIX:-/usr/local}"

if command -v npm >/dev/null && node -e '
    const [major, minor] = process.versions.node.split(".").map(Number);
    process.exit(major > 22 || (major === 22 && minor >= 12) || (major === 20 && minor >= 19) ? 0 : 1);
' 2>/dev/null; then
    echo "Node.js $(node --version) is recent enough"
    exit 0
fi

case "$(uname -m)" in
    x86_64) arch=x64 ;;
    aarch64) arch=arm64 ;;
    *) echo "Please install Node.js 24 by hand, no download for $(uname -m)" >&2; exit 1 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
name="node-${NODE_VERSION}-linux-${arch}"
url="https://nodejs.org/dist/${NODE_VERSION}"

echo "Installing Node.js ${NODE_VERSION}..."
curl -fsSL -o "$tmp/$name.tar.gz" "$url/$name.tar.gz"
curl -fsSL -o "$tmp/SHASUMS256.txt" "$url/SHASUMS256.txt"
(cd "$tmp" && grep " $name.tar.gz\$" SHASUMS256.txt | sha256sum -c --quiet -)

mkdir -p "$PREFIX/lib/nodejs" "$PREFIX/bin"
tar -xzf "$tmp/$name.tar.gz" -C "$PREFIX/lib/nodejs" --no-same-owner
for tool in node npm npx; do
    ln -sfn "$PREFIX/lib/nodejs/$name/bin/$tool" "$PREFIX/bin/$tool"
done
echo "Node.js $("$PREFIX/bin/node" --version) installed in $PREFIX"
