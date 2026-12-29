#!/bin/bash
# Fails the build when a version would not fit in the Google speaker code, which would crash the app at launch.
# At most three parts, each 6 digits or fewer.
for version in "$MARKETING_VERSION" "$CURRENT_PROJECT_VERSION"; do
  if ! [[ "$version" =~ ^[0-9]{1,6}(\.[0-9]{1,6}){0,2}$ ]]; then
    echo "error: version '$version' doesn't fit: up to three parts of 6 digits at most. For a date stamp use YYYYMM.DDHHMM."
    exit 1
  fi
done
