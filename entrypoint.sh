#!/bin/bash
set -eo pipefail

# Configuration
COMPOSE_URL="${COMPOSE_URL:-https://raw.githubusercontent.com/blockscout/blockscout/master/docker-compose/no-services.yml}"

echo "Fetching compose repository..."

# Parse the GitHub URL to get repo details
if [[ $COMPOSE_URL =~ github.com/([^/]+)/([^/]+)/.*/(docker-compose/.*)$ ]] || \
   [[ $COMPOSE_URL =~ raw.githubusercontent.com/([^/]+)/([^/]+)/([^/]+)/(docker-compose/.*)$ ]]; then

    OWNER="${BASH_REMATCH[1]}"
    REPO="${BASH_REMATCH[2]}"
    if [[ $COMPOSE_URL =~ /([^/]+)/(docker-compose/.*)$ ]]; then
        BRANCH="${BASH_REMATCH[1]}"
        COMPOSE_PATH="${BASH_REMATCH[2]}"
    else
        BRANCH="master"
        COMPOSE_PATH="${BASH_REMATCH[4]}"
    fi

    # Clone just the docker-compose directory
    git clone --depth 1 --branch "${BRANCH}" --sparse \
        "https://github.com/${OWNER}/${REPO}.git" repo-temp

    cd repo-temp
    git sparse-checkout set docker-compose
    cd docker-compose

    # Use docker-compose config to resolve all extends into a single file
    TARGET_FILE=$(basename "${COMPOSE_PATH}")
    echo "Resolving ${TARGET_FILE} with all extends..."

    # This resolves all extends and produces a single merged file
    # Then removes build sections and converts bind mounts to named volumes
    docker-compose -f "${TARGET_FILE}" config | \
        python3 -c "
import sys, yaml, os

data = yaml.safe_load(sys.stdin)

# Track volumes we need to create
named_volumes = {}

if data and 'services' in data:
    # Remove build sections and fix volumes
    for service_name, service in data['services'].items():
        if 'build' in service:
            del service['build']

        # Remove container_name to avoid conflicts
        if 'container_name' in service:
            del service['container_name']

        # Remove port bindings to avoid conflicts (we access via docker network)
        # For proxy, remap to custom port if provided
        if 'ports' in service:
            if service_name == 'proxy':
                proxy_port = os.environ.get('PROXY_PORT', '80')
                service['ports'] = [f'{proxy_port}:80']
            else:
                del service['ports']

        # Convert bind mounts to named volumes
        if 'volumes' in service:
            new_volumes = []
            for volume in service['volumes']:
                if isinstance(volume, str) and ':' in volume:
                    parts = volume.split(':')
                    local_path = parts[0]

                    # Convert local paths to named volumes
                    if local_path.startswith('./') or local_path.startswith('/app/'):
                        # Skip config file mounts
                        if '.conf' in local_path or '.template' in local_path:
                            continue

                        # Convert data directories to named volumes
                        if 'blockscout-db-data' in local_path:
                            volume_name = 'blockscout-db-data'
                            named_volumes[volume_name] = {}
                            new_volumes.append(f'{volume_name}:{parts[1]}')
                        elif 'redis-data' in local_path:
                            volume_name = 'redis-data'
                            named_volumes[volume_name] = {}
                            new_volumes.append(f'{volume_name}:{parts[1]}')
                        elif 'stats-db-data' in local_path:
                            volume_name = 'stats-db-data'
                            named_volumes[volume_name] = {}
                            new_volumes.append(f'{volume_name}:{parts[1]}')
                        elif 'logs' in local_path:
                            volume_name = 'logs'
                            named_volumes[volume_name] = {}
                            new_volumes.append(f'{volume_name}:{parts[1]}')
                        else:
                            # Skip other local mounts
                            continue
                    else:
                        new_volumes.append(volume)
                else:
                    new_volumes.append(volume)
            service['volumes'] = new_volumes if new_volumes else None
            if service['volumes'] is None:
                del service['volumes']

# Add volumes section if we created any
if named_volumes:
    if 'volumes' not in data:
        data['volumes'] = {}
    data['volumes'].update(named_volumes)

yaml.dump(data, sys.stdout, default_flow_style=False)
" > /app/docker-compose.yml

    # Copy necessary files from repo-temp to app directory
    if [ -d "services" ]; then
        cp -r services /app/
    fi
    if [ -d "proxy" ]; then
        cp -r proxy /app/
    fi

    cd /app
    rm -rf repo-temp

else
    echo "Unsupported URL format. Downloading single file..."
    curl -L -f -S "${COMPOSE_URL}" -o docker-compose.yml
fi

echo "Starting services..."
PROJECT_NAME="${PROJECT_NAME:-app}"
exec docker-compose -p "${PROJECT_NAME}" up
