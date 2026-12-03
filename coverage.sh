#!/bin/bash
# Generates the coverage report and lcov.info (src/ only). Fork tests run when ETH_RPC_URL is set; the mainnet-case
# replays are left out because they take ~10 minutes and do not exercise extra hook code.
set -e

forge coverage --ir-minimum --report lcov --no-match-path "test/fork/mainnetCases/*"

EXCLUDE="*test* *lib/* *node_modules* *script*"
lcov \
    --rc branch_coverage=1 \
    --remove lcov.info $EXCLUDE \
    --output-file forge-pruned-lcov.info \
    --ignore-errors inconsistent,unused

if [ "$CI" != "true" ]; then
    genhtml forge-pruned-lcov.info \
        --rc branch_coverage=1 \
        --output-directory coverage \
        --ignore-errors inconsistent
fi
