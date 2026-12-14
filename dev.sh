#!/usr/bin/env bash

set -e

cd "$(dirname "$0")"

watchexec \
    --restart \
    --clear \
    --watch src \
    --watch gleam.toml \
    --watch manifest.toml \
    --watch .env \
    --exts gleam \
    -- "set -a; source .env; set +a; gleam run"
