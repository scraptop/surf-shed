# Working in a shell on the server

**You should not normally need this.** Everything routine is driven from your own
machine by the `prod-*` recipes in the root [justfile](../justfile):

    just prod-ps          # what is running
    just prod-logs django # follow logs
    just prod-up          # start
    just prod-down        # stop
    just prod-migrate     # apply migrations
    just prod-manage ...  # any manage.py command
    just prod-disk        # free space
    just prod-prune       # reclaim disk

This file is for when that is not enough: the box is misbehaving, docker itself
is unhappy, or you are poking at something there is no recipe for. There is
deliberately no justfile on the server — these are plain shell commands.

## Getting there

    just remote-surfshed-login    # normal user
    just remote-root-login        # root, for system-level things

    cd /home/surfshed/cookiecutter-server

## Compose commands need the production file

The server has no `COMPOSE_FILE` exported, so a bare `docker compose` will pick
the wrong file. Either pass it every time:

    docker compose -f docker-compose.production.yml ps

or export it once per session, which the rest of this file assumes:

    export COMPOSE_FILE=docker-compose.production.yml

## Containers

    docker compose ps
    docker compose logs -f            # everything
    docker compose logs -f django     # one service
    docker compose logs --tail=100 traefik

    docker compose up -d --remove-orphans
    docker compose down
    docker compose restart django

    docker compose exec django bash   # shell inside the running container

## Django

    docker compose run --rm django python manage.py migrate
    docker compose run --rm django python manage.py showmigrations
    docker compose run --rm django python manage.py createsuperuser
    docker compose run --rm django python manage.py shell

Nothing applies migrations automatically — `compose/production/django/start`
runs `collectstatic` and then execs gunicorn. If a deploy carried migrations,
they are your job.

The booking flow authenticates against a user named `linsurf`
(`surf_shed/booking/views.py`). If it is missing, booking and cancellation fail.

## Images and disk

This is the usual reason to be here. The droplet is small and `docker load`
never removes the images it replaces, so they pile up.

    df -h /home/surfshed /var/lib
    du -h /usr/ 2>/dev/null | grep '[0-9\.]\+G'

    docker image ls
    docker image prune -af          # delete everything unused
    docker image rm <image>         # delete one

Loading a bundle shipped by `just deploy`:

    docker load -i docker_prod_bundle.tar

Images are built on your machine, never here — the droplet has ~1GB of RAM and
the django build runs out of memory. See [how_to_deploy.md](how_to_deploy.md).

## Database

    docker compose exec postgres backup
    docker compose exec postgres backups        # list them
    docker compose exec postgres psql -U debug -l

Full guide:
<https://cookiecutter-django.readthedocs.io/en/latest/4-guides/docker-postgres-backups.html>

## TLS and Traefik

Certificates come from Let's Encrypt via ACME and live in the
`production_traefik` volume, not in the repo.

    docker compose logs -f traefik
    docker volume inspect surf_shed_production_traefik

To read the config baked into the image:

    docker run --rm -it --entrypoint /bin/ash surf_shed_production_traefik \
      -c "cat /etc/traefik/traefik.yml"

## Things that live only here

`.envs/.production/` is gitignored — the production secrets exist on this box
and in your local working copy, and nowhere else. `rsync-pwd` has no `--delete`,
so a deploy will not wipe them, but nothing backs them up either.
