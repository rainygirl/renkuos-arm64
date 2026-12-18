# A camera for RenkuOS that is no camera (RENKU_CAMERA=test): colour bars
# with a white block going across, for tests and for runners with no
# camera -- never the Mac's own. QEMU starts this for each connection to
# 10.0.2.100:2287, as it starts tools/qemu-notch/camera for the Mac's camera
# (see camera.m there for what goes over the connection: the same).
#
#   perl tools/camera-test.pl     stdin and stdout are the connection
use strict;
use warnings;
use Time::HiRes qw(time sleep);

$SIG{PIPE} = 'IGNORE';
binmode STDIN;
binmode STDOUT;

my $line = '';
while (1) {
	my $n = sysread(STDIN, my $c, 1);
	exit 0 unless $n;
	last if $c eq "\n";
	$line .= $c;
	exit 0 if length($line) > 160;
}
my ($width, $height, $rate) = $line =~ /^RENKU-CAMERA 1 (\d+) (\d+)(?: (\d+))?/
	or do { print "RENKU-CAMERA 0 request not understood\n"; exit 0 };
($width, $height) = (640, 480)
	if $width < 2 || $height < 1 || $width > 1920 || $height > 1080;
$width &= ~1;
$rate = 30 if !$rate || $rate < 1 || $rate > 60;

sub out { my $data = shift; while (length $data) { my $n = syswrite(STDOUT, $data); exit 0 unless $n; substr($data, 0, $n) = ''; } }

# BT.601 video range: white, yellow, cyan, green, magenta, red, blue, black
my @bars = ([235, 128, 128], [210, 16, 146], [170, 166, 16], [145, 54, 34],
	[106, 202, 222], [81, 90, 240], [41, 240, 110], [16, 128, 128]);
my $row = '';
for (my $x = 0; $x < $width; $x += 2) {
	my ($y, $cb, $cr) = @{$bars[int($x * 8 / $width)]};
	$row .= pack('C4', $y, $cb, $y, $cr);
}
my $frame = $row x $height;
my $size = length $frame;
my $block = $width >= 32 ? int($width / 16) & ~1 : 2;
my $white = pack('C4', 235, 128, 235, 128) x ($block / 2);
my ($top, $bottom) = (int($height * 3 / 8), int($height * 5 / 8));

out("RENKU-CAMERA 1 $width $height yuyv test\n");
my $next = time;
for (my $n = 0; ; $n++) {
	my $f = $frame;
	my $left = ($n * 4) % ($width - $block + 2) & ~1;
	substr($f, ($_ * $width + $left) * 2, $block * 2) = $white for $top .. $bottom;
	out('FRAM' . pack('V', $size) . $f);
	$next += 1 / $rate;
	my $wait = $next - time;
	if ($wait > 0) { sleep $wait } else { $next = time }
}
