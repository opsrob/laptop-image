#!/usr/bin/bash
# Lets the Gramps Web Sync addon save its password in the GNOME keyring. The
# Gramps Flatpak ships without the Python "keyring" package and can't talk to
# the Secret Service, so copy the packages the image carries into the app's
# per-user site-packages and grant that one D-Bus name. Run at every login by
# laptop-image-gramps-keyring.service, so a Flatpak runtime with a new Python
# version is picked up too.
set -euo pipefail

app=org.gramps_project.Gramps
src=/usr/share/laptop-image/gramps-keyring

# Not installed yet (first boot, before flatpak-preinstall): next login.
flatpak info "$app" >/dev/null 2>&1 || exit 0

pyver=$(flatpak run --command=python3 "$app" -c 'import sys; print("%d.%d" % sys.version_info[:2])')
dest="$HOME/.var/app/$app/data/python/lib/python$pyver/site-packages"
mkdir -p "$dest"
# Drop metadata of earlier versions, or two would be visible after a bump.
rm -rf "$dest"/keyring-*.dist-info "$dest"/jaraco[._]*.dist-info "$dest"/more_itertools-*.dist-info
cp -r "$src"/. "$dest"/

flatpak override --user --talk-name=org.freedesktop.secrets "$app"
