#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
root=$(pwd -P)
version=$(dpkg-parsechangelog -S Version)
upstream=${version%-*}
if [ "$#" -gt 1 ]; then
    echo "Usage: $0 [upstream-revision]" >&2
    exit 2
fi
revision=${1:-v$upstream}
distribution=$(dpkg-parsechangelog -S Distribution)
if [ "$distribution" = unstable ]; then
    version="$version~ppa1"
fi
archive="ttrek_${upstream}.orig.tar.gz"

revision_version=$(git show "$revision:ttrek.json" | python3 -c 'import json, sys; print(json.load(sys.stdin)["version"])')
if [ "$revision_version" != "$upstream" ]; then
    echo "Revision $revision has upstream version $revision_version, expected $upstream." >&2
    exit 1
fi
"$root/bin/prepare-source.py" "$revision"
mkdir -p "build/ppa-v$upstream"
output=$(mktemp -d "$root/build/ppa-v$upstream/$version.XXXXXX")
cp "dist/ttrek-$upstream.tar.gz" "$output/$archive"

# Use the current Ubuntu packaging with the tagged upstream sources.
tar -xzf "$output/$archive" -C "$output" --exclude="ttrek-$upstream/debian"
cp -R debian "$output/ttrek-$upstream/debian"
cd "$output/ttrek-$upstream"
if [ "$distribution" = unstable ]; then
    {
        printf 'ttrek (%s) resolute; urgency=medium\n' "$version"
        tail -n +2 debian/changelog
    } > debian/changelog.ppa
    mv debian/changelog.ppa debian/changelog
fi
dpkg-buildpackage -S -si -nc -d -us -uc
printf '\nUnsigned PPA upload: %s/ttrek_%s_source.changes\n' "$output" "$version"
