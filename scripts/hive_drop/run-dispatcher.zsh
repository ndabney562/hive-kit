#!/bin/zsh
set -euo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
here=${0:A:h}
exec /opt/homebrew/bin/python3.12 "$here/dispatcher.py" "$@"
