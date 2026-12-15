#!/usr/bin/perl
# A folder of the Mac, served to RenkuOS (arm64-patch 0064's renku_macfs).
#
#   perl mac-folder.pl <folder> [<file holding the volume's name>]
#
# run-qemu-renku-arm64.sh has QEMU start this for each connection the guest
# makes to 10.0.2.100:2284 (a guestfwd), the connection on its stdin and
# stdout. Requests a line each, fields split by tabs, paths starting with
# "/" and below the folder only, with %, tab and newline as %25, %09, %0A:
#
#   HELLO                    OK <name>
#   STAT p                   OK <d|f> <size> <mtime> <mode, octal>
#   LIST p                   OK <bytes>, then lines "name type size mtime
#                            mode" (tab-separated), names escaped
#   READ p offset length     OK <bytes>, then the bytes
#   WRITE p offset length    (the bytes follow the line) OK <written>
#   CREATE p mode | MKDIR p mode | UNLINK p | RMDIR p | RENAME p to |
#   TRUNCATE p size | UTIME p mtime | CHMOD p mode    OK
#   STATFS                   OK <block size> <blocks> <free blocks>
#   EVENTS                   OK, and the connection is one for changes from
#                            then on: the guest names folders it shows with
#                            "WATCH p" (no answer), and gets a line
#                            "CREATED|REMOVED|CHANGED <TAB> p <TAB> name" for
#                            each entry of them that changed on the Mac; the
#                            folders are looked at once a second, the 64
#                            named last
#
# An error is "ERR <errno name>". Nothing outside the folder is reachable: no
# "." or ".." in a path, and a symbolic link that leads out of the folder
# counts as missing. Names are handed to the guest composed (NFC), as Haiku
# keeps them; macOS's own litter (.DS_Store, ._*) is not shown.
use strict;
use warnings;
use Cwd qw(realpath);
use Errno;
use Fcntl qw(O_WRONLY O_RDWR O_CREAT O_EXCL SEEK_SET);
use POSIX ();
use Time::HiRes ();
use Unicode::Normalize qw(NFC);

my $root = realpath($ARGV[0] // "") or exit 1;
-d $root or exit 1;
my $name = $root =~ m{([^/]+)$} ? $1 : "Mac";
if (defined $ARGV[1] && open(my $nameFile, "<", $ARGV[1])) {
	my $line = <$nameFile>;
	if (defined $line) {
		chomp $line;
		$name = $line if length $line;
	}
	close $nameFile;
}
binmode STDIN;
binmode STDOUT;

my $buffered = "";

sub read_line {
	while (1) {
		my $end = index($buffered, "\n");
		if ($end >= 0) {
			my $line = substr($buffered, 0, $end);
			substr($buffered, 0, $end + 1) = "";
			return $line;
		}
		my $got = sysread(STDIN, my $chunk, 65536);
		return undef unless $got;
		$buffered .= $chunk;
	}
}

sub read_bytes {
	my ($length) = @_;
	while (length($buffered) < $length) {
		my $got = sysread(STDIN, my $chunk, $length - length($buffered));
		return undef unless $got;
		$buffered .= $chunk;
	}
	my $bytes = substr($buffered, 0, $length);
	substr($buffered, 0, $length) = "";
	return $bytes;
}

sub answer {
	my ($line, $bytes) = @_;
	my $out = "$line\n" . ($bytes // "");
	while (length $out) {
		my $sent = syswrite(STDOUT, $out);
		exit 0 unless defined $sent;
		substr($out, 0, $sent) = "";
	}
}

sub error_name {
	my $error = $! + 0;
	for my $name (qw(ENOENT EEXIST ENOTDIR EISDIR ENOTEMPTY EACCES EPERM
			ENOSPC EROFS EINVAL ENAMETOOLONG EXDEV EBUSY EDQUOT)) {
		my $value = eval "Errno::$name()";
		return $name if defined $value && $value == $error;
	}
	return "EIO";
}

sub escape {
	my ($text) = @_;
	$text =~ s/%/%25/g;
	$text =~ s/\t/%09/g;
	$text =~ s/\n/%0A/g;
	return $text;
}

sub unescape {
	my ($text) = @_;
	$text =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
	return $text;
}

sub inside {
	my ($path) = @_;
	return defined $path && ($path eq $root || index($path, "$root/") == 0);
}

# The Mac path of a guest path, or undef (errno set) when it is not one.
# $follow: the entry itself is followed when it is a link (STAT, READ ...);
# otherwise only its folder is (UNLINK, RENAME, CREATE ...).
sub mac_path {
	my ($guestPath, $follow) = @_;
	$guestPath = unescape($guestPath // "");
	if ($guestPath !~ m{^/} || grep { $_ eq "." || $_ eq ".." } split m{/}, $guestPath) {
		$! = Errno::EINVAL();
		return undef;
	}
	$guestPath =~ s{/+$}{};
	return $root if $guestPath eq "";
	my $path = $root . $guestPath;
	my ($folder) = $path =~ m{^(.*)/[^/]+$};
	my $realFolder = realpath($folder);
	if (!inside($realFolder)) {
		$! = Errno::ENOENT();
		return undef;
	}
	if ($follow && -l $path) {
		my $target = realpath($path);
		if (!inside($target)) {
			$! = Errno::ENOENT();
			return undef;
		}
	}
	return $path;
}

sub stat_fields {
	my ($path) = @_;
	my @st = stat($path) or return ();
	return ((-d _ ? "d" : "f"), $st[7], $st[9], sprintf("%o", $st[2] & 0777));
}

sub shown {
	my ($entry) = @_;
	return $entry ne "." && $entry ne ".." && $entry ne ".DS_Store"
		&& $entry !~ /^\._/;
}

my %requests = (
	HELLO => sub {
		answer("OK\t" . escape($name));
	},
	STAT => sub {
		my $path = mac_path($_[0], 1) // return answer("ERR\t" . error_name());
		my @fields = stat_fields($path) or return answer("ERR\t" . error_name());
		answer(join("\t", "OK", @fields));
	},
	LIST => sub {
		my $path = mac_path($_[0], 1) // return answer("ERR\t" . error_name());
		opendir(my $dir, $path) or return answer("ERR\t" . error_name());
		my $listing = "";
		while (defined(my $entry = readdir $dir)) {
			next unless shown($entry);
			my $full = "$path/$entry";
			next if -l $full && !inside(realpath($full));
			my @fields = stat_fields($full) or next;
			my $shownName = NFC(do { my $n = $entry; utf8::decode($n); $n });
			utf8::encode($shownName);
			$listing .= join("\t", escape($shownName), @fields) . "\n";
		}
		closedir $dir;
		answer("OK\t" . length($listing), $listing);
	},
	READ => sub {
		my ($guestPath, $offset, $length) = @_;
		$length = 4 * 1024 * 1024 if ($length // 0) > 4 * 1024 * 1024;
		my $path = mac_path($guestPath, 1) // return answer("ERR\t" . error_name());
		open(my $file, "<:raw", $path) or return answer("ERR\t" . error_name());
		sysseek($file, $offset // 0, SEEK_SET) or return answer("ERR\t" . error_name());
		my $data = "";
		while (length($data) < $length) {
			my $got = sysread($file, my $chunk, $length - length($data));
			last unless $got;
			$data .= $chunk;
		}
		close $file;
		answer("OK\t" . length($data), $data);
	},
	WRITE => sub {
		my ($guestPath, $offset, $length) = @_;
		# the bytes come whether the write can be done or not
		my $data = read_bytes($length // 0);
		exit 0 unless defined $data;
		my $path = mac_path($guestPath, 1) // return answer("ERR\t" . error_name());
		sysopen(my $file, $path, O_WRONLY) or return answer("ERR\t" . error_name());
		binmode $file;
		sysseek($file, $offset // 0, SEEK_SET) or return answer("ERR\t" . error_name());
		my $written = 0;
		while ($written < length $data) {
			my $sent = syswrite($file, $data, length($data) - $written, $written);
			return answer("ERR\t" . error_name()) unless defined $sent;
			$written += $sent;
		}
		close $file or return answer("ERR\t" . error_name());
		answer("OK\t$written");
	},
	CREATE => sub {
		my ($guestPath, $mode) = @_;
		my $path = mac_path($guestPath, 0) // return answer("ERR\t" . error_name());
		sysopen(my $file, $path, O_WRONLY | O_CREAT | O_EXCL, oct($mode // "644"))
			or return answer("ERR\t" . error_name());
		close $file;
		answer("OK");
	},
	MKDIR => sub {
		my ($guestPath, $mode) = @_;
		my $path = mac_path($guestPath, 0) // return answer("ERR\t" . error_name());
		mkdir($path, oct($mode // "755")) or return answer("ERR\t" . error_name());
		answer("OK");
	},
	UNLINK => sub {
		my $path = mac_path($_[0], 0) // return answer("ERR\t" . error_name());
		if (-d $path && !-l $path) {
			$! = Errno::EISDIR();
			return answer("ERR\t" . error_name());
		}
		unlink($path) or return answer("ERR\t" . error_name());
		# what macOS put next to it
		my ($folder, $entry) = $path =~ m{^(.*)/([^/]+)$};
		unlink("$folder/._$entry");
		answer("OK");
	},
	RMDIR => sub {
		my $path = mac_path($_[0], 0) // return answer("ERR\t" . error_name());
		# a folder that holds only what is not shown counts as empty
		if (opendir(my $dir, $path)) {
			my @hidden = grep { $_ ne "." && $_ ne ".." && !shown($_) } readdir $dir;
			closedir $dir;
			unlink("$path/$_") for @hidden;
		}
		rmdir($path) or return answer("ERR\t" . error_name());
		answer("OK");
	},
	RENAME => sub {
		my ($from, $to) = @_;
		my $fromPath = mac_path($from, 0) // return answer("ERR\t" . error_name());
		my $toPath = mac_path($to, 0) // return answer("ERR\t" . error_name());
		if ($fromPath eq $root || $toPath eq $root) {
			$! = Errno::EBUSY();
			return answer("ERR\t" . error_name());
		}
		rename($fromPath, $toPath) or return answer("ERR\t" . error_name());
		answer("OK");
	},
	TRUNCATE => sub {
		my ($guestPath, $size) = @_;
		my $path = mac_path($guestPath, 1) // return answer("ERR\t" . error_name());
		truncate($path, $size // 0) or return answer("ERR\t" . error_name());
		answer("OK");
	},
	UTIME => sub {
		my ($guestPath, $mtime) = @_;
		my $path = mac_path($guestPath, 1) // return answer("ERR\t" . error_name());
		utime(undef, $mtime // time, $path) or return answer("ERR\t" . error_name());
		answer("OK");
	},
	CHMOD => sub {
		my ($guestPath, $mode) = @_;
		my $path = mac_path($guestPath, 1) // return answer("ERR\t" . error_name());
		chmod(oct($mode // "644"), $path) or return answer("ERR\t" . error_name());
		answer("OK");
	},
	STATFS => sub {
		# df -k: 1024-byte blocks, the volume holding the folder
		open(my $df, "-|", "df", "-k", $root) or return answer("OK\t1024\t0\t0");
		my @lines = <$df>;
		close $df;
		my @fields = split ' ', ($lines[1] // "");
		return answer("OK\t1024\t0\t0") unless @fields >= 4;
		answer("OK\t1024\t$fields[1]\t$fields[3]");
	},
);

# The listing of a folder, as LIST shows it: name -> "type size mtime".
sub listing_of {
	my ($path) = @_;
	my %entries;
	opendir(my $dir, $path) or return undef;
	while (defined(my $entry = readdir $dir)) {
		next unless shown($entry);
		my $full = "$path/$entry";
		next if -l $full && !inside(realpath($full));
		my @fields = stat_fields($full) or next;
		my $shownName = NFC(do { my $n = $entry; utf8::decode($n); $n });
		utf8::encode($shownName);
		$entries{$shownName} = join(" ", @fields[0 .. 2]);
	}
	closedir $dir;
	return \%entries;
}

sub watch_changes {
	answer("OK");
	my (%listings, @order);
	my $in = "";
	vec($in, fileno(STDIN), 1) = 1;
	my $scanned = Time::HiRes::time();
	while (1) {
		# (what came with EVENTS is already in $buffered)
		my $wait = $scanned + 1 - Time::HiRes::time();
		my $ready = index($buffered, "\n") >= 0 ? 1
			: $wait <= 0 ? 0 : select(my $readable = $in, undef, undef, $wait);
		if ($ready > 0) {
			if (index($buffered, "\n") < 0) {
				my $got = sysread(STDIN, my $chunk, 65536);
				exit 0 unless $got;
				$buffered .= $chunk;
			}
			while ((my $end = index($buffered, "\n")) >= 0) {
				my $line = substr($buffered, 0, $end);
				substr($buffered, 0, $end + 1) = "";
				$line =~ s/\r$//;
				my ($request, $guestPath) = split /\t/, $line, -1;
				next unless ($request // "") eq "WATCH" && defined $guestPath;
				my $path = mac_path($guestPath, 1) // next;
				@order = grep { $_ ne $guestPath } @order;
				push @order, $guestPath;
				# (named again: what it held is what it is compared with)
				$listings{$guestPath} //= [$path, listing_of($path) // {}];
				delete $listings{shift @order} while @order > 64;
			}
			next;
		}
		$scanned = Time::HiRes::time();
		for my $guestPath (@order) {
			my ($path, $old) = @{$listings{$guestPath}};
			my $new = listing_of($path) // {};
			my $out = "";
			for my $entry (keys %$new) {
				my $kind = !exists $old->{$entry} ? "CREATED"
					: $old->{$entry} ne $new->{$entry} ? "CHANGED" : next;
				$out .= "$kind\t$guestPath\t" . escape($entry) . "\n";
			}
			for my $entry (keys %$old) {
				$out .= "REMOVED\t$guestPath\t" . escape($entry) . "\n"
					unless exists $new->{$entry};
			}
			$listings{$guestPath}[1] = $new;
			next unless length $out;
			chop $out;
			answer($out);
		}
	}
}
$requests{EVENTS} = \&watch_changes;

while (defined(my $line = read_line())) {
	$line =~ s/\r$//;
	my ($request, @arguments) = split /\t/, $line, -1;
	my $handler = $requests{$request // ""};
	if (!$handler) {
		answer("ERR\tEINVAL");
		next;
	}
	$handler->(@arguments);
}
