#!/usr/bin/perl
# Echo loop: answers each stdin line at once on stdout; logs the wall time it saw each line.
use strict; use Time::HiRes qw(time);
$| = 1;
my $log = shift(@ARGV) . "echo-$$.log";
open(my $fh, '>', $log) or die "log: $!";
my $old = select($fh); $| = 1; select($old);
while (my $l = <STDIN>) {
    chomp $l;
    printf $fh "%.6f %s\n", time, $l;
    print "$l\n" if $l =~ /^\d+$/;   # only pings echo; other lines are just logged
}
