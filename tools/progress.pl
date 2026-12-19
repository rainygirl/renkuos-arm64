#!/usr/bin/perl
#
# How far a download has come: its size, the part of it here, the speed
# and the time left -- one line that updates itself on a terminal, a plain
# line now and then (every quarter, and at the end) in a log, as CI keeps.
#
#   perl tools/progress.pl LABEL OUT URL [curl options...]
#       downloads URL into OUT with curl (-fL; -C - to go on with an OUT
#       that is there, as the options say), showing LABEL's progress on
#       standard error. Exits with curl's own status.
#
#   require "tools/progress.pl";   # from another Perl script
#       my $p = RenkuProgress->new($label, $total);
#       $p->update($bytes_so_far); ... $p->done;
#
# RENKU_PROGRESS=tty|plain|none picks the kind of output instead of the
# terminal deciding (tests/progress.sh uses it).
use strict;
use warnings;

package RenkuProgress;

use Time::HiRes qw(time);

sub mode {
	my $m = $ENV{RENKU_PROGRESS} // '';
	return $m if $m =~ /^(tty|plain|none)$/;
	return -t STDERR ? 'tty' : 'plain';
}

sub size {	# bytes, as the Finder counts them
	my ($n) = @_;
	return sprintf('%.1f GB', $n / 1e9) if $n >= 1e9;
	return sprintf('%.0f MB', $n / 1e6) if $n >= 10e6;
	return sprintf('%.1f MB', $n / 1e6) if $n >= 1e6;
	return sprintf('%.0f KB', $n / 1e3);
}

sub duration {
	my ($s) = @_;
	$s = int($s + 0.5);
	return "$s s" if $s < 60;
	return sprintf('%d min %d s', $s / 60, $s % 60) if $s < 600;
	return sprintf('%d min', ($s + 30) / 60) if $s < 3600;
	return sprintf('%d h %d min', $s / 3600, ($s % 3600) / 60);
}

sub new {	# label, total bytes (0 or undef: not known yet), bytes there at the start
	my ($class, $label, $total, $start) = @_;
	my $self = bless { label => $label, total => $total || 0, start => $start || 0,
		t0 => time, last => 0, said => -1, mode => mode(), width => 0 }, $class;
	return $self;
}

sub total { my ($self, $t) = @_; $self->{total} = $t if $t; $self->{total} }

sub line {
	my ($self, $now) = @_;
	my $total = $self->{total};
	my $elapsed = time - $self->{t0};
	my $got = $now - $self->{start};
	my $rate = $elapsed > 0.5 && $got > 0 ? $got / $elapsed : 0;
	my $text = "$self->{label}  " . size($now);
	if ($total) {
		$text .= ' of ' . size($total) . sprintf('  %3d%%', $now * 100 / $total);
	}
	$text .= sprintf('  %s/s', size($rate)) if $rate;
	if ($total && $rate && $now < $total && ($total - $now) / $rate >= 1) {
		$text .= '  about ' . duration(($total - $now) / $rate) . ' left';
	}
	return $text;
}

sub update {
	my ($self, $now) = @_;
	my $mode = $self->{mode};
	return if $mode eq 'none';
	if ($mode eq 'tty') {
		return if time - $self->{last} < 0.25;
		$self->{last} = time;
		my $text = $self->line($now);
		# the line before, wiped: a shorter one leaves nothing behind
		print STDERR "\r  $text\033[K";
		return;
	}
	# plain: a line at each quarter (or every 30 s when the size is not
	# known, after the first 3 s it may take to be known)
	my $total = $self->{total};
	return if !$total && time - $self->{t0} < 3;
	if ($total) {
		my $quarter = int($now * 4 / $total);
		$quarter = 3 if $quarter > 3;
		return if $quarter <= $self->{said};
		$self->{said} = $quarter;
	} else {
		return if time - $self->{last} < 30;
		$self->{last} = time;
	}
	print STDERR '  ', $self->line($now), "\n";
}

sub done {	# bytes there at the end; ok (default true)
	my ($self, $now, $ok) = @_;
	$ok //= 1;
	return if $self->{mode} eq 'none';
	my $text = $ok
		? "$self->{label}  " . size($now) . ' in ' . duration(time - $self->{t0})
		: "$self->{label}  stopped at " . size($now) . ($self->{total} ? ' of ' . size($self->{total}) : '');
	print STDERR $self->{mode} eq 'tty' ? "\r  $text\033[K\n" : "  $text\n";
}

package main;

# ---------------------------------------------------------------- curl
sub download {
	my ($label, $out, $url, @opts) = @_;
	my $start = -s $out || 0;
	my $resume = grep { $_ eq '-C' } @opts;
	$start = 0 unless $resume;
	my $headers = "$out.headers";
	unlink $headers;
	my $pid = fork() // die "fork: $!\n";
	if ($pid == 0) {
		exec('curl', '-fL', '-sS', '-D', $headers, '-o', $out, @opts, $url) or exit 127;
	}
	my $p = RenkuProgress->new($label, 0, $start);
	my $total = 0;
	while (1) {
		my $gone = waitpid($pid, 1);	# WNOHANG
		if (!$total && open(my $h, '<', $headers)) {
			# the last answer's (after redirects): a 206's whole size, a
			# 200's own length
			my ($length, $range, $status) = (0, 0, 0);
			while (my $l = <$h>) {
				if ($l =~ m{^HTTP/\S+\s+(\d+)}) { ($status, $length, $range) = ($1, 0, 0) }
				elsif ($l =~ /^content-length:\s*(\d+)/i) { $length = $1 }
				elsif ($l =~ m{^content-range:\s*bytes\s+\d+-\d+/(\d+)}i) { $range = $1 }
			}
			close $h;
			# (file:// has no status line, only a length)
			if ($status == 0 || ($status >= 200 && $status < 300)) {
				$total = $range || ($status == 206 ? $start + $length : $length);
				$p->total($total) if $total;
			}
		}
		last if $gone == $pid;
		$p->update(-s $out || 0);
		select(undef, undef, undef, 0.2);
	}
	my $rc = $? >> 8;
	unlink $headers;
	$p->done(-s $out || 0, $rc == 0);
	return $rc;
}

unless (caller) {
	@ARGV >= 3 or die "usage: $0 LABEL OUT URL [curl options...]\n";
	exit download(@ARGV);
}

1;
