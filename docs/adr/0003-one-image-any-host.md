# ADR 0003: One image runs on any host; releases are images that CI publishes

## Status

Accepted

## Context

Before this decision, a deploy cloned the repository on the server and ran
`docker compose up -d --build`. The repository also carried an nginx service with TLS config and
certbot steps, and the deployment documents named one hosting provider, instance type, and region.

This caused three problems:

- The server built its own image. Two deploys of one commit could get different dependency
  versions, because only the direct dependencies are pinned. A fresh build failed for this reason
  (`pyarrow` 25+ needs NumPy 2, and `langchain` 0.3.7 forbids it).
- Each new container downloaded the reranker model from Hugging Face at startup.
- The repository chose a host for the operator. A host that already has a reverse proxy, TLS, or
  backups had to remove or work around the ones in this repository.

## Decision

1. A release is one container image. CI builds it on a `v*` tag on `main`, after the lint and the
   unit tests pass, and pushes it to `ghcr.io/arunjoyt/contract-intelligence:<version>`
   (`.github/workflows/release.yml`).
2. The `app` and `frontend` services run the same image. Only the start command differs.
3. The image installs CPU-only torch and holds the reranker model. A container needs no GPU
   libraries and no model download.
4. The repository names no host. `deploy/compose.yml` is an example, not a tested deploy for one
   host. `docs/DEPLOYMENT.md` § "What a host must give" lists what the host supplies: the HTTPS
   proxy, the hostnames, the secrets, and the backups.
5. A release can send an event to a deployment repository (`DEPLOY_REPOSITORY`). That repository
   holds the host-specific config. This repository does not need to know about it.

## Rationale

- **Build once.** The image that passed the tests is the image that runs. The server does not
  resolve dependencies again.
- **Small, fast containers.** CPU-only torch removes several GB of CUDA libraries that the
  reranker never uses. The baked model makes startup independent of Hugging Face.
- **The host owns what it already has.** A reverse proxy, TLS, and backups are host concerns.
  Each host does them differently, so this repository lists the requirements and stops there.

## Consequences

- To deploy a change, tag a release. `git pull` on a server is no longer the upgrade path.
- The release workflow smoke-tests the image (`GET /health`, Hugging Face offline). It does not test
  a proxy or a host. The operator tests those.
- Without a lock file, the image still depends on the versions that pip resolves at build time. The
  image fixes them for that release. #100 (`uv`) would fix them in the repository.
- `docker-compose.yml` stays for local development and builds from source.

## References

- #153: release image and host-neutral repository
- #100: lock dependencies with `uv`
