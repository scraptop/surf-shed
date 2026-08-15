export COMPOSE_FILE := "docker-compose.local.yml"

# Production server. Every prod-* recipe drives it from here over ssh, so there
# is no justfile on the server and nothing to keep in sync with this one.
ssh_key := "/home/sam/.ssh/surfshed/surfshed"
prod_host := "surfshed@64.226.71.127"
root_host := "root@64.226.71.127"
prod_dir := "/home/surfshed/cookiecutter-server"
ssh_prod := "ssh -i " + ssh_key + " " + prod_host
prod_compose := "docker compose -f docker-compose.production.yml"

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

# --- production, driven from here -------------------------------------------
# Escape hatches only. Normal operations are the prod-* recipes below; see
# docs/on_the_server.md for what to run once you are in a shell there.

# remote-surfshed-login: Drop into a shell on the server.
remote-surfshed-login:
  ssh -i {{ssh_key}} {{prod_host}}

# remote-root-login: Drop into a root shell on the server.
remote-root-login:
  ssh -i {{ssh_key}} {{root_host}}

# Args interpolate unquoted, so shell operators like && are evaluated locally.
# remote-surfshed-cmd: Run one simple command on the server.
remote-surfshed-cmd *args:
  ssh -i {{ssh_key}} {{prod_host}} {{args}}

# remote-root-cmd: As above, as root.
remote-root-cmd *args:
  ssh -i {{ssh_key}} {{root_host}} {{args}}

# prod-up: Start production containers.
prod-up:
  @{{ssh_prod}} 'cd {{prod_dir}} && {{prod_compose}} up -d --remove-orphans'

# prod-down: Stop production containers.
prod-down:
  @{{ssh_prod}} 'cd {{prod_dir}} && {{prod_compose}} down'

# prod-ps: Show what is running in production.
prod-ps:
  @{{ssh_prod}} 'cd {{prod_dir}} && {{prod_compose}} ps'

# prod-logs: Follow production logs (optionally a service, e.g: just prod-logs django).
prod-logs *args:
  @{{ssh_prod}} 'cd {{prod_dir}} && {{prod_compose}} logs -f {{args}}'

# prod-migrate: Apply database migrations on production. Nothing else runs them.
prod-migrate:
  @{{ssh_prod}} 'cd {{prod_dir}} && {{prod_compose}} run --rm django python manage.py migrate'

# ssh -t so interactive commands work: createsuperuser, shell, changepassword.
# prod-manage: Executes `manage.py` command on production.
prod-manage +args:
  @ssh -t -i {{ssh_key}} {{prod_host}} 'cd {{prod_dir}} && {{prod_compose}} run --rm django python manage.py {{args}}'

# Each load deletes its tar afterwards - disk is the scarce resource here, and
# rsync will resend it next time. The && means a failed load keeps the file.

# prod-load: Load the shipped image bundle on the server.
prod-load:
  @{{ssh_prod}} 'cd {{prod_dir}} && docker load -i docker_prod_bundle.tar && rm -f docker_prod_bundle.tar'

# prod-load-django: Load the shipped django image on the server.
prod-load-django:
  @{{ssh_prod}} 'cd {{prod_dir}} && docker load -i docker_django.tar && rm -f docker_django.tar'

# prod-load-traefik: Load the shipped traefik image on the server.
prod-load-traefik:
  @{{ssh_prod}} 'cd {{prod_dir}} && docker load -i docker_traefik.tar && rm -f docker_traefik.tar'

# prod-disk: Show free space on the server.
prod-disk:
  @{{ssh_prod}} 'df -h /home/surfshed /var/lib'

# prod-prune: Delete unused images on the server to reclaim disk.
prod-prune:
  @{{ssh_prod}} 'docker image prune -af'

# rsync-pwd: Ship the working directory (not the git commit) to the server.
rsync-pwd:
  rsync -avh -e 'ssh -i {{ssh_key}}' --exclude='db.sqlite3' --exclude='.git/' --exclude='.venv/' ./ {{prod_host}}:{{prod_dir}}

# prod-build: Build production images locally.
prod-build:
    @echo "Building production images..."
    @{{prod_compose}} build

# prod-build-django: Build only the django production image locally.
prod-build-django:
    @echo "Building production django image..."
    @{{prod_compose}} build django

# prod-build-traefik: Build only the traefik production image locally.
prod-build-traefik:
    @echo "Building production traefik image..."
    @{{prod_compose}} build traefik

# check-remote-disk: Fail unless the server can receive and load an image bundle.
check-remote-disk bundle="docker_prod_bundle.tar":
    #!/usr/bin/env bash
    set -euo pipefail

    # Sized against the real file, so this must run after the matching save.
    bundle="{{bundle}}"
    if [ ! -f "$bundle" ]; then
      echo "check-remote-disk: no $bundle here - run the matching docker-save-* recipe first." >&2
      exit 1
    fi

    bundle_kb=$(du -k "$bundle" | cut -f1)
    # rsync stores the bundle once, 'docker load' unpacks it again, and the
    # images it replaces stay on disk until they are pruned.
    needed_kb=$(( bundle_kb * 2 + {{deploy_headroom_mb}} * 1024 ))

    # Check the filesystem the bundle lands on and the one docker unpacks into.
    # On a single-volume droplet they are the same and the min is right anyway.
    # /var/lib stands in for /var/lib/docker, which surfshed cannot stat.
    free_kb=$({{ssh_prod}} "df -Pk /home/surfshed /var/lib | tail -n +2" \
      | tr -s ' ' | cut -d' ' -f4 | sort -n | head -1)

    if [ -z "$free_kb" ]; then
      echo "check-remote-disk: could not read free space off the server - refusing to deploy blind." >&2
      exit 1
    fi

    echo "bundle $(( bundle_kb / 1024 )) MiB, need $(( needed_kb / 1024 )) MiB free, server has $(( free_kb / 1024 )) MiB"

    if [ "$free_kb" -lt "$needed_kb" ]; then
      echo "check-remote-disk: not enough room on the server - nothing was uploaded." >&2
      echo "Free some up with 'just prod-prune', or look with 'just prod-disk'." >&2
      exit 1
    fi
    echo "check-remote-disk: ok"

# deploy: Build, ship and restart production. One command, start to finish.
deploy: prod-build docker-save-all (check-remote-disk "docker_prod_bundle.tar") rsync-pwd prod-load prod-up
    @echo "Deployed. Watch it with: just prod-logs django"

# The fast path: django is the only image your code changes.
# deploy-django: As deploy, but ships only the django image.
deploy-django: prod-build-django docker-save-django (check-remote-disk "docker_django.tar") rsync-pwd prod-load-django prod-up
    @echo "Deployed django. Watch it with: just prod-logs django"

# deploy-traefik: As deploy, but ships only the traefik image.
deploy-traefik: prod-build-traefik docker-save-traefik (check-remote-disk "docker_traefik.tar") rsync-pwd prod-load-traefik prod-up
    @echo "Deployed traefik. Watch it with: just prod-logs traefik"

# deploy-restart: Reload the shipped bundle and restart, without rebuilding.
deploy-restart: prod-load prod-up
    @echo "Production restarted. Watch it with: just prod-logs django"

# The tars these write are what rsync-pwd carries to the server; the matching
# prod-load-* recipe unpacks them there. Nothing loads them locally - the images
# were just built here, so there would be nothing to load them from.

# docker-save-all: Bundle all four production images into one tar.
docker-save-all:
  docker save -o docker_prod_bundle.tar surf_shed_production_django surf_shed_production_traefik surf_shed_production_nginx surf_shed_production_postgres

# docker-save-django: Save just the django production image.
docker-save-django:
  docker save -o docker_django.tar surf_shed_production_django

# docker-save-traefik: Save just the traefik production image.
docker-save-traefik:
  docker save -o docker_traefik.tar surf_shed_production_traefik

docker-clean:
  @echo "https://depot.dev/blog/docker-clear-cache"

check-stuff-inside-docker:
  docker run --rm -it --entrypoint /bin/ash surf_shed_production_traefik -c "cat /etc/traefik/traefik.yml"

django:
  docker compose -f docker-compose.local.yml run --rm django python manage.py compilemessages
