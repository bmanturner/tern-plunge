#!/bin/sh
# Prints only the quoted texts of `boxes` lines (the bundle's readout) from a run's stdout.
grep -o '  "[^"]*"$' "$1" | sed 's/^  "//; s/"$//'
