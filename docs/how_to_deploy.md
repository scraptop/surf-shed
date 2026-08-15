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

That is the whole thing. It chains six steps and stops if any of them fails:

1. `prod-build` — builds the production images locally.
2. `docker-save-all` — bundles django, traefik, nginx and postgres into
   `docker_prod_bundle.tar`.
3. `check-remote-disk` — refuses to continue unless the server has room.
4. `rsync-pwd` — ships the working directory and the tar to the server.
5. `prod-load` — loads the images there, then deletes the tar.
6. `prod-up` — recreates the containers on the new images.

### The fast path

Your code lives in the django image; traefik, nginx and postgres rarely change.
When only the app changed, ship one image instead of four:

    just deploy-django

Same six steps, scoped to django. `just deploy-traefik` does the same for
traefik. Both are safe to use whenever you are unsure — `just deploy` is only
needed when a Dockerfile other than django's changed.

Two things worth knowing:

- **rsync ships your working directory, not the git commit.** Uncommitted edits
  go out too. Commit before deploying if you want the server to match history.
- `.envs/.production/` is gitignored, so the production secrets reach the server
  by rsync and by nothing else. `rsync-pwd` has no `--delete`, so a missing local
  copy will not wipe the server's.

### The disk check

`check-remote-disk` measures the real bundle and requires

    2 x bundle size + deploy_headroom_mb

free on the server, taking the smaller of `/home/surfshed` and `/var/lib`. The
doubling is deliberate: rsync stores the tar once, `docker load` unpacks it
again, and the images being replaced are not freed until they are pruned.
`deploy_headroom_mb` is a variable at the top of the justfile, default 1024.

It runs *after* the bundle is built but *before* the upload, so a full server
costs you a local build and nothing else. If it fails:

    just prod-disk     # look
    just prod-prune    # reclaim

## Migrations

**Nothing runs migrations automatically.** `compose/production/django/start` does
`collectstatic` and then execs gunicorn — that is all.

If the deploy contains migrations, apply them once `just deploy` has finished:

    just prod-migrate

Check before you deploy whether you need this at all:

    just manage makemigrations --check --dry-run

## First-time server setup

Only needed once, or after rebuilding the droplet.

### Superuser and the booking user

    just prod-manage createsuperuser

The booking flow authenticates against a user named `linsurf` — see
`surf_shed/booking/views.py`. It must exist or booking and cancellation fail.

### Site domain

Django's sites framework ships pointing at `example.com`. Fix it once:

    just prod-manage shell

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

    just prod-disk
    just prod-prune

**Out of memory during build.** Build locally, never on the droplet. That is what
`prod-build` is for.

**Watching a deploy land:**

    just prod-ps
    just prod-logs django
    just prod-logs traefik

If you need a shell on the box itself, see [on_the_server.md](on_the_server.md).

## Known rough edges

- `remote-root-cmd` and `remote-surfshed-cmd` interpolate their arguments
  unquoted, so shell operators like `&&` are evaluated by your *local* shell.
  They are fine for simple commands; use `remote-surfshed-login` for anything
  compound.
