#!/usr/bin/env bash
set -e

IMAGE_NAME="my-debian"
CONTAINER_NAME="my-debian-container-anajmi"

# Host folder to share with Docker
HOST_FOLDER="$(pwd)/lfs"
CONTAINER_FOLDER="/workspace"

if ! docker image inspect "$IMAGE_NAME" >/dev/null 2>&1; then
    echo "Building Docker image..."
    docker build -t "$IMAGE_NAME" .
fi

if docker container inspect "$CONTAINER_NAME" >/dev/null 2>&1; then
    if [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME")" != "true" ]; then
        echo "Waking up existing container..."
        docker start "$CONTAINER_NAME"
    else
        echo "Container is already running."
    fi
else
    echo "Creating container..."

    docker run -dit \
        --privileged \
        --name "$CONTAINER_NAME" \
        --mount type=bind,source="$HOST_FOLDER",target="$CONTAINER_FOLDER" \
        --workdir "$CONTAINER_FOLDER" \
        "$IMAGE_NAME"
fi

echo "Entering container..."
docker exec -it \
    --workdir "$CONTAINER_FOLDER" \
    "$CONTAINER_NAME" \
    /bin/bash




