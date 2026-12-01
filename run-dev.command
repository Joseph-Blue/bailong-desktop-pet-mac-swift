#!/bin/zsh
set -eu
cd "${0:A:h}"
./build.command
exec ./launch.command
