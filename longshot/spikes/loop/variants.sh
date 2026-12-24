#!/bin/bash
# Builds variant packages of pkg/ that probe manifest limits (modules, source size, images),
# runs each through `tern plugin test` and prints the first line of its result.
cd "$(dirname "$0")"
rm -rf variants && mkdir -p variants

noise_png() { # noise_png FILE W H: random RGBA pixels, so the file barely compresses
	python3 - "$1" "$2" "$3" <<'EOF'
import os, struct, sys, zlib
f, w, h = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
raw = b"".join(b"\x00" + os.urandom(w * 4) for _ in range(h))
ch = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
open(f, "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
                    + ch(b"IDAT", zlib.compress(raw, 1)) + ch(b"IEND", b""))
EOF
}

variant() { # variant NAME: fresh copy of pkg with only the open scenario
	rm -rf "variants/$1" && cp -R pkg "variants/$1" && rm -f "variants/$1"/tests/0[2-9]*.txt
}

run() { # run DIR [LABEL]
	local out
	if out=$(tern plugin test "variants/$1" --out "out/variants/${2:-$1}" 2>&1); then
		printf '%-14s passed (block opened, open scenario green)\n' "${2:-$1}"
	else
		printf '%-14s %s\n' "${2:-$1}" "$(echo "$out" | grep -m1 -E 'error|not a plugin' | sed 's|/private/tmp/tern-engine-spike/loop/||')"
	fi
}

set_modules() { sed -i '' "s|^modules = .*|modules = [$2]|" "variants/$1/plugin.toml"; }
set_images() { sed -i '' "s|^images = .*|images = [$2]|" "variants/$1/plugin.toml"; }

# 32 modules (3 real + 29 stubs) is the documented maximum; 33 is one over.
for n in 32 33; do
	variant "mod$n"
	list='"util.luau", "sub/deep.luau", "big.luau"'
	for i in $(seq 4 "$n"); do echo "return {}" > "variants/mod$n/m$i.luau"; list="$list, \"m$i.luau\""; done
	set_modules "mod$n" "$list"
	run "mod$n"
done

# Two modules with the same file stem in different folders.
variant dupstem
mkdir -p variants/dupstem/other && echo 'return { name = "other" }' > variants/dupstem/other/deep.luau
set_modules dupstem '"util.luau", "sub/deep.luau", "other/deep.luau", "big.luau"'
run dupstem

# Entry + modules over 1 MiB (big.luau is ~300 KiB; four copies push past it).
variant src1mib
for i in 2 3 4; do cp variants/src1mib/big.luau "variants/src1mib/big$i.luau"; done
set_modules src1mib '"util.luau", "sub/deep.luau", "big.luau", "big2.luau", "big3.luau"'
run src1mib src1mib-under
set_modules src1mib '"util.luau", "sub/deep.luau", "big.luau", "big2.luau", "big3.luau", "big4.luau"'
run src1mib

# Images: 32 vs 33 files, one file over 256 KiB, the total over 1 MiB, a non-PNG, large dimensions.
for n in 32 33; do
	variant "img$n"
	list='"sprite.png"'
	for i in $(seq 2 "$n"); do cp pkg/sprite.png "variants/img$n/i$i.png"; list="$list, \"i$i.png\""; done
	set_images "img$n" "$list"
	run "img$n"
done
variant imgbig
noise_png variants/imgbig/huge.png 260 260
set_images imgbig '"sprite.png", "huge.png"'
echo "huge.png bytes: $(wc -c < variants/imgbig/huge.png)"
run imgbig
variant imgtotal
list='"sprite.png"'
for i in 1 2 3 4 5; do noise_png "variants/imgtotal/n$i.png" 250 250; list="$list, \"n$i.png\""; done
set_images imgtotal "$list"
echo "imgtotal bytes: $(cat variants/imgtotal/n?.png variants/imgtotal/sprite.png | wc -c)"
run imgtotal
variant imgjpg  # PNG bytes under a .jpg name
cp pkg/sprite.png variants/imgjpg/photo.jpg
set_images imgjpg '"sprite.png", "photo.jpg"'
run imgjpg
variant imgnotpng  # a .png name holding text
echo "not an image" > variants/imgnotpng/bad.png
set_images imgnotpng '"sprite.png", "bad.png"'
run imgnotpng
variant imgdims
python3 - <<'EOF'
import struct, zlib
w, h = 8192, 8
raw = b"".join(b"\x00" + b"\xff\x00\x00\xff" * w for _ in range(h))
ch = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
open("variants/imgdims/wide.png", "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)) + ch(b"IDAT", zlib.compress(raw, 9)) + ch(b"IEND", b""))
EOF
set_images imgdims '"sprite.png", "wide.png"'
run imgdims

# Requiring ~900 KiB of modules during mount: does compiling them count against the 50 ms mount budget?
variant src900req
for i in 2 3; do cp variants/src900req/big.luau "variants/src900req/big$i.luau"; done
set_modules src900req '"util.luau", "sub/deep.luau", "big.luau", "big2.luau", "big3.luau"'
sed -i '' 's|^local big = require("big").*|local big = require("big"); local _b2, _b3 = require("big2"), require("big3")|' variants/src900req/ui.luau
echo "src900req UI source bytes: $(cat variants/src900req/ui.luau variants/src900req/util.luau variants/src900req/sub/deep.luau variants/src900req/big*.luau | wc -c)"
run src900req

# Bracket: ~600 KiB required at load.
variant src600req
cp variants/src600req/big.luau variants/src600req/big2.luau
set_modules src600req '"util.luau", "sub/deep.luau", "big.luau", "big2.luau"'
sed -i '' 's|^local big = require("big").*|local big = require("big"); local _b2 = require("big2")|' variants/src600req/ui.luau
run src600req

# Bracket: ~450 KiB required at load (big + a 150 KiB half copy).
variant src450req
head -c 153600 variants/src450req/big.luau | sed '$d' > variants/src450req/half.luau
printf 'M.count = 0\nreturn M\n' >> variants/src450req/half.luau
set_modules src450req '"util.luau", "sub/deep.luau", "big.luau", "half.luau"'
sed -i '' 's|^local big = require("big").*|local big = require("big"); local _h = require("half")|' variants/src450req/ui.luau
run src450req

# Staged loading: ~600 KiB in two modules, the second required from a timer after mount.
variant src600lazy
cp variants/src600lazy/big.luau variants/src600lazy/big2.luau
set_modules src600lazy '"util.luau", "sub/deep.luau", "big.luau", "big2.luau"'
cat > variants/src600lazy/tests/01-open.txt <<'EOT'
size 1400 900
palette "New Game Spike"
key Enter
expect-node .tm
wait 200
expect-node "[data-v='lazy big2 count=3552']"
EOT
sed -i '' 's|^	for ms in ticks do$|	ui.after(100, function(u) say(u, "lazy", "lazy big2 count=" .. require("big2").count) end)\n	for ms in ticks do|' variants/src600lazy/ui.luau
run src600lazy

# Focus on mount: without ui.focus, and without tabindex (keys go only to the focused node).
cat > /tmp/tern-engine-spike/loop/measure/focus-probe.txt <<'EOT'
size 1400 900
palette "New Game Spike"
key Enter
expect-node .tm
key a
expect-node "[data-v='kd=1 ku=1']"
EOT
variant nofocus
sed -i '' '/^	ui.focus("stage")$/d' variants/nofocus/ui.luau
cp measure/focus-probe.txt variants/nofocus/tests/01-open.txt
run nofocus
variant notabindex
sed -i '' '/ui.attr("stage", "tabindex", "0")/d' variants/notabindex/ui.luau
cp measure/focus-probe.txt variants/notabindex/tests/01-open.txt
run notabindex
