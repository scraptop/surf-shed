export COMPOSE_FILE := "docker-compose.local.yml"

# Free space (MiB) the server must still have left after a deploy.
deploy_headroom_mb := "1024"

## Just does not yet manage signals for subprocesses reliably, which can lead to unexpected behavior.
## Exercise caution before expanding its usage in production environments.
## For more information, see https://github.com/casey/just/issues/2473 .


# Default command to list all available commands.
default:
    @just --list

# build: Build python image.
build:
    @echo "Building python image..."
    @docker compose build

# up: Start up containers.
up:
    @echo "Starting up containers..."
    @docker compose up -d --remove-orphans

# down: Stop containers.
down:
    @echo "Stopping containers..."
    @docker compose down

# prune: Remove containers and their volumes.
prune *args:
    @echo "Killing containers and removing volumes..."
    @docker compose down -v {{args}}

# logs: View container logs
logs *args:
    @docker compose logs -f {{args}}

# manage: Executes `manage.py` command.
manage +args:
    @docker compose run --rm django python ./manage.py {{args}}

# digitalocean server stuff
remote-root-cmd *args:
  ssh -i /home/sam/.ssh/surfshed/surfshed root@64.226.71.127 {{args}}

remote-root-login:
  ssh -i /home/sam/.ssh/surfshed/surfshed root@64.226.71.127

remote-surfshed-cmd *args:
  ssh -i /home/sam/.ssh/surfshed/surfshed surfshed@64.226.71.127 {{args}}

remote-surfshed-login:
  ssh -i /home/sam/.ssh/surfshed/surfshed surfshed@64.226.71.127

# do_surfshead is an alias for surfshed@ip-address
rsync-pwd:
  rsync -avh -e 'ssh -i /home/sam/.ssh/surfshed/surfshed' --exclude='db.sqlite3' --exclude='.git/' --exclude='.venv/' --include './.venvs/.*' ./ surfshed@64.226.71.127:/home/surfshed/cookiecutter-server

# prod-build: Build production images locally.
prod-build:
    @echo "Building production images..."
    @docker compose -f docker-compose.production.yml build

# check-remote-disk: Fail unless the server can receive and load the image bundle.
check-remote-disk:
    #!/usr/bin/env bash
    set -euo pipefail

    # Sized against the real bundle, so this must run after docker-save-all.
    bundle="docker_prod_bundle.tar"
    if [ ! -f "$bundle" ]; then
      echo "check-remote-disk: no $bundle here - run 'just docker-save-all' first." >&2
      exit 1
    fi

    bundle_kb=$(du -k "$bundle" | cut -f1)
    # rsync stores the bundle once, 'docker load' unpacks it again, and the
    # images it replaces stay on disk until they are pruned.
    needed_kb=$(( bundle_kb * 2 + {{deploy_headroom_mb}} * 1024 ))

    # Check the filesystem the bundle lands on and the one docker unpacks into.
    # On a single-volume droplet they are the same and the min is right anyway.
    # /var/lib stands in for /var/lib/docker, which surfshed cannot stat.
    free_kb=$(ssh -i /home/sam/.ssh/surfshed/surfshed surfshed@64.226.71.127 \
      "df -Pk /home/surfshed /var/lib | tail -n +2" | tr -s ' ' | cut -d' ' -f4 | sort -n | head -1)

    if [ -z "$free_kb" ]; then
      echo "check-remote-disk: could not read free space off the server - refusing to deploy blind." >&2
      exit 1
    fi

    echo "bundle $(( bundle_kb / 1024 )) MiB, need $(( needed_kb / 1024 )) MiB free, server has $(( free_kb / 1024 )) MiB"

    if [ "$free_kb" -lt "$needed_kb" ]; then
      echo "check-remote-disk: not enough room on the server - nothing was uploaded." >&2
      echo "Free some up, e.g: just remote-surfshed-cmd docker image prune -a" >&2
      exit 1
    fi
    echo "check-remote-disk: ok"

# deploy: Build, check the server has room, and ship production images.
deploy: prod-build docker-save-all check-remote-disk rsync-pwd
    @echo "Shipped. Now run: just deploy-restart"

# deploy-restart: Load the shipped images and restart production.
deploy-restart:
    @ssh -i /home/sam/.ssh/surfshed/surfshed surfshed@64.226.71.127 'cd cookiecutter-server && just -f server.just load && just -f server.just up'

# build docker locally and save to tar
docker-save-all:
  docker save -o docker_prod_bundle.tar surf_shed_production_django surf_shed_production_traefik surf_shed_production_nginx surf_shed_production_postgres

docker-save-django:
  docker save -o docker_django surf_shed_production_django

docker-save-traefik:
  docker save -o docker_traefik.tar surf_shed_production_traefik

docker-load:
  docker load -i docker_prod_bundle.tar

docker-load-django:
  docker load -i docker_django.tar

docker-clean:
  @echo "https://depot.dev/blog/docker-clear-cache"

check-stuff-inside-docker:
  docker run --rm -it --entrypoint /bin/ash surf_shed_production_traefik -c "cat /etc/traefik/traefik.yml"

django:
  docker compose -f docker-compose.local.yml run --rm django python manage.py compilemessages
