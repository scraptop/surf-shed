# How to deploy

Production is a single DigitalOcean droplet: `surfshed@64.226.71.127`, project
checked out at `/home/surfshed/cookiecutter-server`.

## Why the tar dance

The droplet has ~1GB of RAM and limited disk. It cannot build the django image
itself — the build runs out of memory. So images are built **on your machine**,
saved to a tar, shipped over rsync, and loaded on the server.

This matters: `docker-compose.production.yml` gives the django service only a
media volume, with no bind-mount of the source. Production runs the code baked
into the **image**, not the code sitting in the rsynced directory. Skipping the
build and only rsyncing deploys nothing.

## Routine deploy

From the project root on your machine:

    just deploy
    just deploy-restart

`just deploy` chains four steps and stops if any fails:

1. `prod-build` — builds the production images locally.
2. `docker-save-all` — bundles django, traefik, nginx and postgres into
   `docker_prod_bundle.tar`.
3. `check-remote-disk` — refuses to continue unless the server has room.
4. `rsync-pwd` — ships the working directory and the tar to the server.

`just deploy-restart` then loads the images and restarts the stack over ssh.

Two things worth knowing:

- **rsync ships your working directory, not the git commit.** Uncommitted edits
  go out too. Commit before deploying if you want the server to match history.
- `.envs/.production/` is gitignored, so the production secrets reach the server
  by rsync and by nothing else. `rsync-pwd` has no `--delete`, so a missing local
  copy will not wipe the server's.

### If `deploy-restart` fails

It assumes `just` is on `PATH` for a **non-interactive** ssh session. If it is
not, fall back to the manual path, which always works:

    just remote-surfshed-login
    cd cookiecutter-server
    just -f server.just load
    just -f server.just up

### The disk check

`check-remote-disk` measures the real bundle and requires

    2 x bundle size + deploy_headroom_mb

free on the server, taking the smaller of `/home/surfshed` and `/var/lib`. The
doubling is deliberate: rsync stores the tar once, `docker load` unpacks it
again, and the images being replaced are not freed until they are pruned.
`deploy_headroom_mb` is a variable at the top of the justfile, default 1024.

It runs *after* the bundle is built but *before* the upload, so a full server
costs you a local build and nothing else. If it fails:

    just remote-surfshed-cmd docker image prune -a
    just -f server.just check-file-size   # on the server

## Migrations

**Nothing runs migrations automatically.** `compose/production/django/start` does
`collectstatic` and then execs gunicorn — that is all. `server.just` has no
migrate recipe either.

If the deploy contains migrations, run them on the server after `load` and before
or just after `up`:

    just remote-surfshed-login
    cd cookiecutter-server
    docker compose -f docker-compose.production.yml run --rm django python manage.py migrate

Check before you deploy whether you need this at all:

    just manage makemigrations --check --dry-run

## First-time server setup

Only needed once, or after rebuilding the droplet.

### Superuser and the booking user

    docker compose -f docker-compose.production.yml run --rm django python manage.py createsuperuser

The booking flow authenticates against a user named `linsurf` — see
`surf_shed/booking/views.py`. It must exist or booking and cancellation fail.

### Site domain

Django's sites framework ships pointing at `example.com`. Fix it once:

    docker compose -f docker-compose.production.yml run --rm django python manage.py shell

    >>> from django.contrib.sites.models import Site
    >>> my_site = Site.objects.get(name='example.com')
    >>> my_site.name = 'mysite.com'
    >>> my_site.domain = 'mysite.com'
    >>> my_site.save()

Background: <https://stackoverflow.com/questions/65733649/>

### Certificates

Traefik handles TLS via Let's Encrypt ACME, persisted in the `production_traefik`
volume. If you are supplying certificates by hand instead, they go in `/certs`.

## Backups

Postgres backups follow the cookiecutter-django guide:
<https://cookiecutter-django.readthedocs.io/en/latest/4-guides/docker-postgres-backups.html>

Handy local shortcuts live in `dev.just`:

    just -f dev.just docker-do-postgres-backup

## Troubleshooting

**Out of disk on the server.** Old images are the usual culprit, since `load`
never removes what it replaces:

    just remote-surfshed-cmd docker image prune -a

**Out of memory during build.** Build locally, never on the droplet. That is what
`prod-build` is for.

**Watching a deploy land:**

    just -f server.just logs django
    just -f server.just logs traefik

## Known rough edges

- `just docker-save-django` writes a file named `docker_django` (no extension),
  but `docker-load-django` and `just -f server.just load-django` both read
  `docker_django.tar`. The single-image shortcut is broken until those agree —
  use the full `just deploy` chain.
- `remote-root-cmd` and `remote-surfshed-cmd` interpolate their arguments
  unquoted, so shell operators like `&&` are evaluated by your *local* shell.
  They are fine for simple commands; use `remote-surfshed-login` for anything
  compound.
