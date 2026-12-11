#!/bin/sh
set -e
cd "$(dirname "$0")/.."
uvx --from fonttools[woff] pyftsubset "$1" --text-file=scripts/hahmlet.txt --layout-features='*' --flavor=woff2 --output-file=public/fonts/hahmlet.woff2
