#!/bin/bash
# Which attribute names does the bundle's ui.attr accept? One variant of min/ per name; a refused
# name faults the instance (not catchable with pcall), and the fault panel's text is printed.
cd "$(dirname "$0")"
mkdir -p variants
printf 'size 1200 700\npalette "New Min Game"\nkey Enter\nexpect-node ".plugin-ui>div"\nwait 100\nboxes ".plugin-ui p"\n' > measure/attr-probe.txt
for name in style data-x id title hidden aria-hidden width src href class; do
	rm -rf "variants/attr-$name" && cp -R min "variants/attr-$name"
	# set this one attribute on the stage during mount
	sed -i '' "s|		ui.focus(\"stage\")|		ui.focus(\"stage\")\\
		ui.attr(\"stage\", \"$name\", \"1\")|" "variants/attr-$name/ui.luau"
	out=$(tern plugin test "variants/attr-$name" measure/attr-probe.txt --out "out/variants/attr-$name" 2>&1 | grep -m1 -o -E 'unsupported[^"]*')
	printf '%-12s %s\n' "$name" "$( [ -z "$out" ] && echo "accepted (no fault panel)" || echo "faults: $out")"
done
