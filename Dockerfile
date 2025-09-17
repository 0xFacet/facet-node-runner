FROM docker/compose:alpine-1.29.2

# Install dependencies in a single layer and clean up cache
RUN apk add --no-cache \
    bash \
    curl \
    jq \
    git \
    python3 \
    py3-yaml \
    && rm -rf /var/cache/apk/*

WORKDIR /app

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]
