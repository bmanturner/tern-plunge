#!/usr/bin/perl
# Gamepad stand-in: emits "T <n> <wall>" at a fixed rate on its own, then exits.
use strict; use Time::HiRes qw(time sleep);
$| = 1;
my ($hz, $secs) = @ARGV; $hz ||= 60; $secs ||= 3;
my $n = int($hz * $secs);
my $t0 = time;
for my $i (1 .. $n) {
    my $due = $t0 + $i / $hz;
    my $d = $due - time; sleep($d) if $d > 0;
    printf "T %d %.6f\n", $i, time;
}
