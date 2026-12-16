#!/usr/bin/perl
# mac-apps.pl <list folder> <shortcuts folder> <command> [<argument> ...]
#
# Mac shortcuts to RenkuOS's applications: for each application in
# <list folder> (what renku_mac, arm64-patch 0074, writes in RenkuOS --
# "list", lines of "<n>\t<signature>\t<path>\t<name>", and <n>.rgba, its
# 128x128 icon in B_RGBA32's byte order -- as the launcher keeps it), an
# application bundle "<name> (RenkuOS).app" in <shortcuts folder>, with that
# icon, which runs <command> <argument>... --open=<signature>: Spotlight,
# Launchpad and the Dock then start RenkuOS's applications as the Mac's.
#
# Bundles are written again only when something in them changed, and the
# bundles this made before for applications no longer in the list go (a
# bundle is this one's when its Info.plist has RenkuOSShortcut). Nothing
# else in <shortcuts folder> is touched. Prints how many there are.
use strict;
use warnings;
use Compress::Zlib qw(compress crc32);
use File::Path qw(make_path remove_tree);

my ($list_dir, $apps_dir, @command) = @ARGV;
die "usage: mac-apps.pl <list folder> <shortcuts folder> <command> [<argument> ...]\n"
	unless defined $apps_dir && @command;

my $size = 128;

sub slurp {
	my ($file) = @_;
	open(my $in, '<:raw', $file) or return undef;
	local $/;
	my $data = <$in>;
	close $in;
	return $data;
}

sub spew {	# writes only what changed; true when it did
	my ($file, $data) = @_;
	my $old = slurp($file);
	return 0 if defined $old && $old eq $data;
	open(my $out, '>:raw', "$file.part") or die "$file: $!\n";
	print $out $data;
	close $out or die "$file: $!\n";
	rename("$file.part", $file) or die "$file: $!\n";
	return 1;
}

sub xml { my $s = shift; $s =~ s/&/&amp;/g; $s =~ s/</&lt;/g; $s =~ s/>/&gt;/g; $s }
sub shell_quote { my $s = shift; $s =~ s/'/'\\''/g; "'$s'" }

# a PNG of the icon: B_RGBA32 is blue, green, red, alpha in memory
sub png {
	my ($bgra) = @_;
	(my $rgba = $bgra) =~ s/(.)(.)(.)(.)/$3$2$1$4/gs;
	my $raw = join('', map { "\0" . substr($rgba, $_ * $size * 4, $size * 4) } 0 .. $size - 1);
	my $chunk = sub {
		my ($type, $data) = @_;
		pack('N', length $data) . $type . $data . pack('N', crc32($type . $data));
	};
	return "\x89PNG\r\n\x1a\n"
		. $chunk->('IHDR', pack('NNCCCCC', $size, $size, 8, 6, 0, 0, 0))
		. $chunk->('IDAT', compress($raw))
		. $chunk->('IEND', '');
}

my $list = slurp("$list_dir/list");
die "no application list in $list_dir (RenkuOS has not written one yet: start it once)\n"
	unless defined $list;
utf8::decode($list);
make_path($apps_dir);

my %wanted;
my $count = 0;
for my $line (split /\n/, $list) {
	my ($n, $signature, $path, $name) = split /\t/, $line;
	next unless defined $name && $n =~ /^\d+$/ && $signature =~ m{^[\w.+-]+/[\w.+-]+$};
	(my $label = $name) =~ s{[/:]}{-}g;
	next if $label =~ /^\./ || $label eq '';
	my $bundle = "$label (RenkuOS).app";
	$wanted{$bundle} = 1;
	$count++;

	my $contents = "$apps_dir/$bundle/Contents";
	make_path("$contents/MacOS", "$contents/Resources");
	(my $id = lc $signature) =~ s{[^a-z0-9.-]}{-}g;
	my $plist = <<"PLIST";
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>@{[xml($label)]}</string>
	<key>CFBundleDisplayName</key><string>@{[xml($label)]}</string>
	<key>CFBundleIdentifier</key><string>com.renkuos.shortcut.@{[xml($id)]}</string>
	<key>CFBundleExecutable</key><string>open-in-renkuos</string>
	<key>CFBundleIconFile</key><string>icon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSUIElement</key><true/>
	<key>RenkuOSShortcut</key><string>@{[xml($signature)]}</string>
</dict>
</plist>
PLIST
	utf8::encode($plist);
	spew("$contents/Info.plist", $plist);
	my $script = "#!/bin/bash\n# opens $signature in RenkuOS (starting it when it is not running)\n"
		. "exec " . join(' ', map { shell_quote($_) } @command, "--open=$signature")
		. " >/dev/null 2>&1\n";
	utf8::encode($script);
	spew("$contents/MacOS/open-in-renkuos", $script);
	chmod 0755, "$contents/MacOS/open-in-renkuos";

	my $icon = slurp("$list_dir/$n.rgba");
	if (defined $icon && length $icon == $size * $size * 4
			&& spew("$contents/Resources/icon.rgba", $icon)) {
		spew("$contents/Resources/icon.png", png($icon));
		if ($^O eq 'darwin') {
			open(my $saved, '>&', \*STDOUT);
			open(STDOUT, '>', '/dev/null');
			system('sips', '-s', 'format', 'icns', "$contents/Resources/icon.png",
				'--out', "$contents/Resources/icon.icns");
			open(STDOUT, '>&', $saved);
		}
		unlink "$contents/Resources/icon.png";
		# the Finder and the Dock read the icon again
		utime(undef, undef, "$apps_dir/$bundle");
	}
}

# the shortcuts of applications that are no longer there
opendir(my $dh, $apps_dir) or die "$apps_dir: $!\n";
for my $entry (readdir $dh) {
	next unless $entry =~ /\.app$/ && !$wanted{$entry};
	my $plist = slurp("$apps_dir/$entry/Contents/Info.plist") // '';
	remove_tree("$apps_dir/$entry") if $plist =~ /<key>RenkuOSShortcut<\/key>/;
}
closedir $dh;
print "$count\n";
