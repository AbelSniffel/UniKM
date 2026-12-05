#!/usr/bin/env bash
# Print an optional compiler -B directory containing baseline startup objects.
# CachyOS's optimized glibc startup object propagates v3/v4 to every executable.
set -euo pipefail
compiler=${1:?Usage: prepare_linux_crt.sh CXX_COMPILER CACHE_DIRECTORY}
cache=${2:?Missing cache directory}
startup=$("$compiler" -print-file-name=Scrt1.o)
notes=$(LC_ALL=C readelf --notes "$startup")
if ! grep -Eq 'ISA needed:.*x86-64-v[234]' <<< "$notes"; then
  exit 0
fi
for tool in pacman curl bsdtar sha256sum; do
  command -v "$tool" >/dev/null || { echo "Baseline startup objects require $tool; alternatively use the Portable Linux workflow." >&2; exit 1; }
done
# core/glibc selects Arch's baseline package, not cachyos-v3/v4/glibc.
# Query the baseline package without resolving upgrades against the host's
# optimized glibc and its version-pinned multilib packages.
read -r checksum url < <(pacman -Sp --nodeps --print-format '%h %l' core/glibc)
[[ $checksum =~ ^[0-9a-f]{64}$ && $url == https://* ]] || { echo 'Invalid baseline glibc package metadata' >&2; exit 1; }
mkdir -p "$cache"
package="$cache/$checksum.pkg.tar.zst"
if [[ ! -f $package ]]; then
  if ! curl --fail --location --proto '=https' --proto-redir '=https' "$url" -o "$package.partial" >&2; then
    # Mirrors can retire a version before this host refreshes its package DB.
    archive="https://archive.archlinux.org/packages/g/glibc/${url##*/}"
    curl --fail --location --proto '=https' --proto-redir '=https' "$archive" -o "$package.partial" >&2
  fi
  mv "$package.partial" "$package"
fi
printf '%s  %s\n' "$checksum" "$package" | sha256sum --check --status || { rm -f "$package"; echo 'Baseline glibc checksum mismatch' >&2; exit 1; }
objects="$cache/$checksum"
mkdir -p "$objects"
# Never extract or link the package's dynamic libraries into the application.
for object in Scrt1.o crt1.o crti.o crtn.o; do
  bsdtar -xOf "$package" "usr/lib/$object" > "$objects/$object"
  notes=$(LC_ALL=C readelf --notes "$objects/$object")
  if grep -Eq 'ISA needed:.*x86-64-v[234]' <<< "$notes"; then
    echo "The selected baseline package still requires an elevated ISA: $object" >&2
    exit 1
  fi
done
printf '%s\n' "$objects"
