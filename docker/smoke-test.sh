#!/usr/bin/env bash
# Start a pushed multi-platform image on each platform and check that it serves
# the website. The containers are stopped but kept, so their logs stay available.
# Usage: docker/smoke-test.sh REPOSITORY@DIGEST PLATFORM...
set -euo pipefail

image=$1
shift

manifest=$(docker buildx imagetools inspect --raw "$image")

for platform in "$@"; do
  # Docker may reuse the image it pulled for another platform when both have the
  # same reference, so run each platform by its own digest.
  digest=$(jq --raw-output --arg platform "$platform" \
    '.manifests[] | select("\(.platform.os)/\(.platform.architecture)" == $platform) | .digest' <<< "$manifest")
  if [[ -z $digest ]]; then
    echo "$image has no $platform image" >&2
    exit 1
  fi

  echo "Testing $platform ($digest)"
  container=$(docker run --detach --quiet --platform "$platform" --publish 127.0.0.1::80 "${image%@*}@$digest")
  trap 'docker logs "$container"; docker stop "$container"' EXIT

  url="http://$(docker port "$container" 80/tcp)"
  # The pages and the simulator come from the website build stage, and the
  # images from the gallery images stage.
  for path in / /gallery /simulator/ /gallery/rainbows.avif /tw/gallery/rainbows-thumbnail.jpg; do
    curl --fail --silent --show-error --output /dev/null \
      --retry 10 --retry-delay 1 --retry-all-errors "$url$path"
    echo "  OK $path"
  done

  trap - EXIT
  docker stop "$container" > /dev/null
done
