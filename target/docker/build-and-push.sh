#!/bin/bash
# Builds and pushes the Elexis build image for the target platform release below.
set -euo pipefail
TAG=2026-12-java25
BASE=maven:3.10.3-eclipse-temurin-25-noble   # keep in sync with FROM in Dockerfile-build
cd "$(dirname "$0")"
docker pull --platform linux/amd64 "$BASE"
docker build --platform linux/amd64 -t "ghcr.io/elexis/docker-build:$TAG" -f Dockerfile-build .
docker push "ghcr.io/elexis/docker-build:$TAG"
