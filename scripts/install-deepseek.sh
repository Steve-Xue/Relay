#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tools
cp tools/deepseek/package.json tools/deepseek/package-lock.json .tools/
npm ci --prefix .tools --ignore-scripts --no-audit --no-fund
.tools/node_modules/.bin/dsh --version
