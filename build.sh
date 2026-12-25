#!/bin/bash
# Compatibility entry point for existing macOS builds.
exec "$(dirname "$0")/macos/build.sh" "$@"
