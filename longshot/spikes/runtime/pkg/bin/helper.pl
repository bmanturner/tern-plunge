#!/usr/bin/perl
# Helper stand-in: logs every stdin line with a wall-clock timestamp, answers `play <id>` and
# `ping <n>` with `ack <id|n>`, `burst <n>` with n `ev <k>` lines. Exits on stdin EOF.
use strict;
use warnings;
use Time::HiRes qw(time);
$| = 1;
my $log = shift // "/dev/null";
open(my $fh, '>>', $log) or die "log $log: $!";
{ my $old = select($fh); $| = 1; select($old); }
printf $fh "%.6f START %d\n", time, $$;
print "ready 0\n";
while (my $l = <STDIN>) {
    chomp $l;
    printf $fh "%.6f %s\n", time, $l;
    if ($l =~ /^(?:play|ping) (\S+)/) { print "ack $1\n"; }
    elsif ($l =~ /^burst (\d+)/) { print "ev $_\n" for 1 .. $1; }
}
printf $fh "%.6f EOF\n", time;
