#!/usr/bin/env bash
# Check the actual bundle, including native assets, before distributing it.
set -euo pipefail
bundle=${1:?Usage: check_linux_isa.sh BUNDLE_DIRECTORY}
command -v readelf >/dev/null
[[ -f "$bundle/unikm" ]] || { echo "Missing executable: $bundle/unikm" >&2; exit 1; }
failed=0
while IFS= read -r -d '' binary; do
  # Asset files are not ELF objects. Do not hide errors on actual ELF files.
  [[ $(od -An -tx1 -N4 "$binary" | tr -d ' \n') == 7f454c46 ]] || continue
  notes=$(LC_ALL=C readelf --notes "$binary")
  if grep -Eq 'ISA needed:.*x86-64-v[234]' <<< "$notes"; then
    echo "Non-portable CPU requirement: $binary" >&2
    grep 'ISA needed:' <<< "$notes" >&2
    failed=1
  fi
done < <(find "$bundle" -type f -print0)
if (( failed )); then
  echo 'Rebuild using the Portable Linux workflow on Ubuntu. Do not strip ISA notes: that does not remove unsupported instructions.' >&2
  exit 1
fi
