#!/usr/bin/env bash
set -euo pipefail
# Run from the project root after installing Flutter.
flutter create --platforms=android --project-name touropia .
flutter pub get
