#!/bin/sh
# Fetches the two references at the revisions this plugin was written against.
set -eu
cd "$(dirname "$0")"
mkdir -p ref
fetch() {
    [ -d "ref/$1" ] && return
    git clone --quiet "https://github.com/shawtymarco/$1" "ref/$1"
    git -C "ref/$1" checkout --quiet "$2"
}
fetch go-multiversion eec5cc8
fetch gophertunnel 6235b3f
