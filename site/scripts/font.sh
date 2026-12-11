#!/usr/bin/env bash
# Rebuilds the headline web font in public/fonts from google/fonts (OFL).
# The subset holds every character used anywhere in src/ and project.json, so editing copy
# never drops a glyph to the fallback font. Rerun after changing copy: bash scripts/font.sh
set -euo pipefail
site="$(cd "$(dirname "$0")/.." && pwd)"
: "${FONT_DIR:?}" "${FONT_FILES:?}"; OUT_PREFIX="${OUT_PREFIX:-}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
node -e '
const fs=require("fs"),path=require("path");const set=new Set();
for(let c=0x20;c<0x7f;c++)set.add(String.fromCharCode(c));
for(const ch of "“”‘’…·—–→←↑↓×÷%°₩「」『』《》〈〉・ㆍ")set.add(ch);
const walk=d=>{for(const e of fs.readdirSync(d,{withFileTypes:true})){const p=path.join(d,e.name);if(e.isDirectory())walk(p);else if(/\.(tsx?|json|md)$/.test(e.name))for(const ch of fs.readFileSync(p,"utf8"))if(ch.codePointAt(0)>0x7f)set.add(ch);}};
walk(process.argv[1]+"/src");for(const ch of fs.readFileSync(process.argv[1]+"/project.json","utf8"))if(ch.codePointAt(0)>0x7f)set.add(ch);
fs.writeFileSync(process.argv[2],[...set].join(""));console.log("glyphs:",set.size);' "$site" "$tmp/glyphs.txt"
base="https://raw.githubusercontent.com/google/fonts/main/ofl/$FONT_DIR"
curl -fsSL -o "$site/public/fonts/OFL.txt" "$base/OFL.txt"
cat > "$tmp/rename.py" <<'PY'
import sys
from fontTools.ttLib import TTFont
src, dst, fam, style = sys.argv[1:5]
f = TTFont(src)
if fam:
    for rec in f["name"].names:
        if rec.nameID in (1, 16): rec.string = fam
        elif rec.nameID == 4: rec.string = f"{fam} {style}"
        elif rec.nameID in (3, 6): rec.string = fam.replace(" ", "") + "-" + style
f.save(dst)
PY
for pair in $FONT_FILES; do
  file="${pair%%:*}"; out="${pair##*:}"
  curl -fsSL -o "$tmp/in.ttf" "$base/$(printf %s "$file" | sed 's/\[/%5B/g; s/\]/%5D/g')"
  uvx --from fonttools --with brotli pyftsubset "$tmp/in.ttf" --text-file="$tmp/glyphs.txt" \
    --layout-features='*' --flavor=woff2 --output-file="$tmp/sub.woff2"
  uvx --from fonttools --with brotli python -I "$tmp/rename.py" "$tmp/sub.woff2" "$site/public/fonts/$OUT_PREFIX$out.woff2" "${RENAME:-}" "${file%%.*}"
done
ls -la "$site/public/fonts"
