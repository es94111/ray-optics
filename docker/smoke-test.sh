#!/usr/bin/env bash
# Start a pushed multi-platform image on each platform, and check that it serves
# the website and finishes open downloads when it is stopped. The containers are
# stopped but kept, so their logs stay available.
# Usage: docker/smoke-test.sh REPOSITORY@DIGEST PLATFORM...
set -euo pipefail

image=$1
shift

manifest=$(docker buildx imagetools inspect --raw "$image")
download=$(mktemp)

fail() {
  echo "$1" >&2
  exit 1
}

for platform in "$@"; do
  # Docker may reuse the image it pulled for another platform when both have the
  # same reference, so run each platform by its own digest.
  digest=$(jq --raw-output --arg platform "$platform" \
    '.manifests[] | select("\(.platform.os)/\(.platform.architecture)" == $platform) | .digest' <<< "$manifest")
  [[ -n $digest ]] || fail "$image has no $platform image"

  # Nothing outside the two temporary directories may need to be writable.
  echo "Testing $platform ($digest)"
  container=$(docker run --detach --quiet --platform "$platform" --publish 127.0.0.1::80 \
    --read-only --tmpfs /run:mode=1777 --tmpfs /var/cache/nginx:mode=1777 \
    --cap-drop ALL --security-opt no-new-privileges "${image%@*}@$digest")
  trap 'docker logs "$container"; docker stop "$container"' EXIT

  user=$(docker inspect --format '{{.Config.User}}' "$container")
  [[ $user == 65532:65532 ]] || fail "The image runs as '$user' instead of 65532:65532"
  echo "  OK runs as $user"

  url="http://$(docker port "$container" 80/tcp)"
  # The pages and the simulator come from the website build stage, and the
  # images from the gallery images stage.
  for path in / /about /gallery/ /simulator/ /gallery/rainbows.avif /tw/gallery/rainbows-thumbnail.jpg; do
    curl --fail --silent --show-error --output /dev/null \
      --retry 10 --retry-delay 1 --retry-all-errors "$url$path"
    echo "  OK $path"
  done

  # curl resolves a relative redirect, so a lost port would show up here.
  redirect=$(curl --silent --output /dev/null --write-out '%{redirect_url}' "$url/gallery")
  [[ $redirect == "$url/gallery/" ]] || fail "/gallery redirects to '$redirect'"
  echo "  OK /gallery redirects to /gallery/"

  # Stop the container while a client is still downloading the largest script.
  size=$(curl --silent --head "$url/simulator/main.js" | tr -d '\r' | awk 'tolower($1) == "content-length:" { print $2 }')
  curl --fail --silent --show-error --limit-rate "$((size / 4))" --output "$download" "$url/simulator/main.js" &
  sleep 1
  docker stop -t 30 "$container" > /dev/null
  wait $! || fail "The download was cut off when the container stopped"
  [[ $(wc -c < "$download") -eq $size ]] || fail "The download is incomplete"
  exit_code=$(docker inspect --format '{{.State.ExitCode}}' "$container")
  [[ $exit_code == 0 ]] || fail "The container stopped with exit code $exit_code"
  echo "  OK finishes an open download when stopped"

  trap - EXIT
done
