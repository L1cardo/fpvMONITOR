#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
case "${1:-}" in
  --check) exec python3 sync.py --check ;;
  --sync) exec python3 sync.py ;;
  --update)
    cd ..
    if [[ $(git branch --show-current) != main ]]; then
      echo 'Run --update on main to fast-forward from origin/main.' >&2
      exit 1
    fi
    git fetch --no-recurse-submodules origin main
    revision=$(git rev-parse FETCH_HEAD)
    if ! git merge-base --is-ancestor HEAD "$revision"; then
      echo 'Local main has separate commits. Resolve the upstream divergence before updating.' >&2
      exit 1
    fi
    if ! git diff --quiet HEAD "$revision" -- harmonyos; then
      echo 'Upstream changed harmonyos/. Review those changes before updating.' >&2
      exit 1
    fi
    for module in third_party/libusb third_party/wifi-sdr; do
      if [[ -e "$module/.git" && $(git -C "$module" rev-parse HEAD) != $(git rev-parse "$revision:$module") ]]; then
        if [[ -n $(git -C "$module" status --porcelain --ignore-submodules=none) ]]; then
          echo "Upstream moved $module and it has local changes. Check them before updating." >&2
          exit 1
        fi
      fi
    done
    git -c submodule.recurse=false merge --ff-only "$revision"
    git submodule update --init --checkout -- third_party/libusb third_party/wifi-sdr
    git -C third_party/wifi-sdr submodule update --init --checkout -- external/devourer
    cd harmonyos
    ;;
  '') ;;
  *) echo "Usage: $0 [--sync|--check|--update]" >&2; exit 2 ;;
esac

# Also run before the CLI in case Hvigor reuses a cached project.
python3 sync.py
exec devecocli build
