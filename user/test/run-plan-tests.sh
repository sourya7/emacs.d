#!/usr/bin/env bash
# Run the plan module tests with the helpers from the PiChat checkout.
# PICHAT_DIR names another checkout.
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
pichat="${PICHAT_DIR:-$HOME/Dev/pichat}"
if [[ ! -f "$pichat/pichat.el" ]]; then
  echo "No PiChat checkout in $pichat" >&2
  exit 1
fi

# Not "-L user": its org.el and pichat.el would hide the real libraries.
exec emacs -Q --batch -L "$pichat" -L "$pichat/test" \
  -l user/pichat-plan-loop.el -l user/test/pichat-plan-loop-test.el \
  -l user/pichat-plan-control.el -l user/pichat-plan-review.el \
  -l user/test/pichat-plan-control-test.el \
  --eval '(ert-run-tests-batch-and-exit "^pichat-plan-")'
