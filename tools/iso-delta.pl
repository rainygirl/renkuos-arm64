#!/usr/bin/perl
#
# A new release's ISO from the one already here and only the blocks that
# changed: two builds of the live image differ in about a tenth of their
# 64 KB blocks (2026.12.15.1 -> .2: 43 MB of 480), the rest only moved.
#
#   tools/iso-delta.pl make ISO > ISO.blocks
#       the list a release carries next to its ISO: the block size, the
#       ISO's size and SHA-256, then each block's SHA-1
#   tools/iso-delta.pl update OLD BLOCKS URL OUT
#       OUT made from OLD's blocks wherever they are in it, the rest from
#       URL (the new ISO, HTTP Range requests, adjacent blocks together);
#       each downloaded block and then the whole of OUT is checked. Exits non-0
#       on any failure, OUT removed: the caller downloads the whole ISO.
#
# Perl and curl only, as on any Mac (the hashes are Digest::SHA's, in C).
use strict;
use warnings;
use Digest::SHA;
use FindBin;

sub usage { die "usage: $0 make ISO > ISO.blocks | update OLD BLOCKS URL OUT\n" }
my $command = shift // usage();

if ($command eq 'make') {
	my $iso = shift // usage();
	my $bs = 65536;
	open(my $in, '<:raw', $iso) or die "$iso: $!\n";
	my $size = -s $in;
	my $whole = Digest::SHA->new(256);
	my @blocks;
	while ((my $got = read($in, my $block, $bs)) > 0) {
		$whole->add($block);
		push @blocks, Digest::SHA::sha1_hex($block);
	}
	print "renku-iso-blocks 1\nblock $bs\nsize $size\nsha256 ", $whole->hexdigest, "\n";
	print "$_\n" for @blocks;
	exit 0;
}

usage() unless $command eq 'update';
my ($old, $list, $url, $out) = @ARGV;
usage() unless defined $out;
$| = 1;

open(my $l, '<', $list) or die "$list: $!\n";
my %head;
while (my $line = <$l>) {
	chomp $line;
	last if $line =~ /^[0-9a-f]{40}$/ && do { $head{first} = $line; 1 };
	my ($key, $value) = split / /, $line, 2;
	$head{$key} = $value;
}
die "$list: not a block list\n" unless ($head{'renku-iso-blocks'} // '') eq '1'
	&& ($head{block} // '') =~ /^\d+$/ && ($head{size} // '') =~ /^\d+$/
	&& ($head{sha256} // '') =~ /^[0-9a-f]{64}$/ && defined $head{first};
my $bs = $head{block};
my @want = ($head{first});
while (my $line = <$l>) {
	chomp $line;
	die "$list: a bad line\n" unless $line =~ /^[0-9a-f]{40}$/;
	push @want, $line;
}
die "$list: " . scalar(@want) . " blocks for $head{size} bytes\n"
	unless @want == int(($head{size} + $bs - 1) / $bs);

# the old image's blocks, by what they hold
open(my $in, '<:raw', $old) or die "$old: $!\n";
my %have;
for (my $offset = 0; (my $got = read($in, my $block, $bs)) > 0; $offset += $got) {
	$have{Digest::SHA::sha1_hex($block)} //= $offset;
}

my $fail = sub { unlink $out; die "delta: $_[0]\n" };
open(my $o, '+>:raw', $out) or die "$out: $!\n";
my @need;
for my $i (0 .. $#want) {
	if (defined(my $from = $have{$want[$i]})) {
		seek($in, $from, 0);
		read($in, my $block, $bs);
		my $length = $i == $#want ? $head{size} - $i * $bs : $bs;
		$block = substr($block, 0, $length);
		seek($o, $i * $bs, 0);
		print $o $block or $fail->("$out: $!");
	} else {
		push @need, $i;
	}
}
close $in;

# what is missing, a request a run of blocks (gaps of one block bridged)
my @runs;
for my $i (@need) {
	if (@runs && $i - $runs[-1][1] <= 2) { $runs[-1][1] = $i } else { push @runs, [$i, $i] }
}
my $fetch = 0;
$fetch += ($_->[1] - $_->[0] + 1) * $bs for @runs;
printf "delta:    %d of %d blocks here; %.0f MB to download in %d requests\n",
	@want - @need, scalar @want, $fetch / 1e6, scalar @runs;
# how far it has come, as tools/progress.pl shows a download (none
# without it: an older copy of the tools)
my $progress;
if (eval { require "$FindBin::Bin/progress.pl"; 1 }) {
	$progress = RenkuProgress->new('What changed', $fetch);
}
my $fetched = 0;
for my $run (@runs) {
	my $start = $run->[0] * $bs;
	my $end = ($run->[1] + 1) * $bs - 1;
	$end = $head{size} - 1 if $end >= $head{size};
	open(my $c, '-|', 'curl', '-fsSL', '--retry', '3', '--max-time', '600',
		'-r', "$start-$end", $url) or $fail->("curl: $!");
	binmode $c;
	my $data = '';
	while ((my $got = read($c, my $chunk, 1 << 16)) > 0) {
		$data .= $chunk;
		$progress->update($fetched + length $data) if $progress;
	}
	close $c or do { $progress->done($fetched, 0) if $progress; $fail->("a download failed ($start-$end)") };
	$fetched += length $data;
	$fail->("$start-$end: " . length($data) . " bytes, not " . ($end - $start + 1))
		unless length($data) == $end - $start + 1;
	for my $i ($run->[0] .. $run->[1]) {
		my $block = substr($data, ($i - $run->[0]) * $bs, $bs);
		$fail->("block $i is not the one listed")
			unless Digest::SHA::sha1_hex($block) eq $want[$i];
	}
	seek($o, $start, 0);
	print $o $data or $fail->("$out: $!");
}
$progress->done($fetched) if $progress;
truncate($o, $head{size});
close $o or $fail->("$out: $!");
my $sha = Digest::SHA->new(256)->addfile($out, 'b')->hexdigest;
$fail->("the image made is not the one released ($sha)") unless $sha eq $head{sha256};
exit 0;
