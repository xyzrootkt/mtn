#!/usr/bin/env bash

set -e

if [ -f .env ]; then
    set -a
    source .env
    set +a
fi

if [ -z "$DISCORD_TOKEN" ]; then
    echo "Error: DISCORD_TOKEN is not set."
    exit 1
fi

gleam run
