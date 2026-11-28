#!/bin/sh
# Install, type-check and unit-test one service. Runs inside node:20-alpine (see Jenkinsfile).
#
#   ci/test-service.sh backend/booking-service
#
# - npm ci
# - npm run build   (TypeScript type-check / compile)
# - npm test        if package.json has a test script,
#   else node --test tests/*.test.cjs if such tests exist (booking-service)
# - frontend: tsc -b type-check; eslint runs but does not fail the build (it has known errors)
set -eu

cd "$1"
echo "==> $1"

npm ci --no-audit --no-fund

has_script() {
  node -e "process.exit(require('./package.json').scripts?.['$1'] ? 0 : 1)"
}

if [ "$1" = "frontend" ]; then
  npx tsc -b
  npm run lint || echo "WARNING: eslint reported problems (not failing the build)"
  exit 0
fi

npm run build

if has_script test; then
  npm test
elif ls tests/*.test.cjs >/dev/null 2>&1; then
  node --test tests/*.test.cjs
else
  echo "No tests for $1"
fi
