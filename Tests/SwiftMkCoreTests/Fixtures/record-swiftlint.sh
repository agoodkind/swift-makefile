#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == *--only-rule* ]]; then
    printf 'restricted\n' >> calls
else
    printf 'full\n' >> calls
fi
printf '[{"file":"%s/Sources/App.swift","line":1,"character":1,"severity":"warning","rule_id":"todo","reason":"unfinished"}]\n' "$PWD"
exit 2
