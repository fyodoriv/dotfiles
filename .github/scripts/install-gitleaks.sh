#!/bin/bash
# Linux audit and Bats use the same Gitleaks build.
set -euo pipefail
cd "${RUNNER_TEMP:?}"
curl -fsSL --retry 3 https://github.com/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz -o gitleaks.tar.gz
echo "551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb  gitleaks.tar.gz" | sha256sum -c -
tar -xzf gitleaks.tar.gz gitleaks
sudo install -m 755 gitleaks /usr/local/bin/gitleaks
