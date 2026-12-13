#!/bin/zsh
set -eu
cd -- "${0:A:h}"
/usr/bin/python3 -B invite.py stop
