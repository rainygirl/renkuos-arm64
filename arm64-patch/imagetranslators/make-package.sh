#!/bin/sh
# Package the arm64 image translators built in generated.arm64 into an hpkg.
set -e
G=/root/renku-arm64-work/generated.arm64
T=$G/objects/haiku/arm64/release/add-ons/translators
W=/tmp/imgtr; rm -rf $W; mkdir -p $W/s/add-ons/Translators
for t in avif/AVIF bmp/BMP gif/GIF hvif/HVIF ico/ICO jpeg/JPEG pcx/PCX png/PNG ppm/PPM psd/PSD raw/RAW rtf/RTF sgi/SGI tga/TGA webp/WebP wonderbrush/WonderBrush; do
	cp $T/${t}Translator $W/s/add-ons/Translators/
done
cat > $W/s/.PackageInfo <<INFO
name			renku_imagetranslators
version			1.0.0-1
architecture	arm64
summary			"Image translators for RenkuOS arm64"
description		"The Haiku data translators for images -- JPEG, PNG, WebP, AVIF, GIF, BMP, ICO, PPM, TGA, SGI, PCX, PSD, HVIF, RAW, WonderBrush -- plus RTF, which the minimum image leaves out. Without them ShowImage opens nothing and a picture set as the desktop background is not drawn. Built from RenkuOS/Source 8484655099 against the libjpeg-turbo, libpng, libwebp (haikuwebkit) and libavif (libavif1.0) the image already ships."
packager		"RENKU <renku@localhost>"
vendor			"Haiku Project"
licenses		{ "MIT" }
copyrights		{ "2001-2026 Haiku, Inc. et al" }
provides		{ renku_imagetranslators = 1.0.0 }
requires		{
	haiku
	haikuwebkit
	libavif1.0
}
INFO
# The Linux build of `package` keeps file attributes in the build tree's
# attribute emulation, $G/attributes/<inode>/, which never forgets a deleted
# file's: a staged file that gets a reused inode would carry a stranger's
# type, signature or icon into the package. So the tool runs with a private
# copy of its libraries whose emulation uses an empty directory of this run
# (the path built into libroot_build.so swapped for one of the same length);
# the shared database is neither read nor changed. The translators need no
# file attributes, and the package must have none.
mkdir $W/lib && cp $G/objects/linux/lib/*.so $W/lib/
old=$(grep -ao '/[[:alnum:]/._-]*/attributes' $W/lib/libroot_build.so | head -1)
new="$W/a"; while [ ${#new} -lt ${#old} ]; do new="${new}a"; done
[ -n "$old" ] && [ ${#new} -eq ${#old} ] || { echo "cannot redirect $old" >&2; exit 1; }
OLD_DB=$old NEW_DB=$new perl -0777 -pi -e 's/\Q$ENV{OLD_DB}\E\0/$ENV{NEW_DB}\0/' $W/lib/libroot_build.so
grep -q "$new" $W/lib/libroot_build.so && mkdir "$new"
export LD_LIBRARY_PATH=$W/lib
P=$G/objects/linux/arm64/release/tools/package/package
$P create -z zlib -C $W/s $W/renku_imagetranslators-1.0.0-1-arm64.hpkg >&2
$P list $W/renku_imagetranslators-1.0.0-1-arm64.hpkg | tail -20 >&2
if $P list -a $W/renku_imagetranslators-1.0.0-1-arm64.hpkg | grep -q '^ *<'; then
	echo "the package has file attributes:" >&2
	$P list -a $W/renku_imagetranslators-1.0.0-1-arm64.hpkg | grep -B1 '^ *<' >&2
	exit 1
fi
