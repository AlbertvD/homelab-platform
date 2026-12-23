# Running the platform on a dev machine

What the platform needs from a machine where development happens (a Mac, or a Linux box with rootless Podman):

- **Pinned tools installed from `checks/tools.tsv`.** The gate reads versions and hashes from that one file
  (`gitleaks`, `node`, `bun`, `supabase`, `postgres`, `semgrep`, and the minimum `git`; `postgres` is a whole unpacked build, and C3 runs its `bin/postgres`, `initdb`, `psql` and `pg_dump`). A machine that installs tools some other way
  must still match the rows.
- **`docker` works.** On a Podman machine `docker` is the podman-docker shim, and `DOCKER_HOST` points at the user's
  Podman socket (`unix:///run/user/<uid>/podman/podman.sock`). Rootless means no ports below 1024, `host.containers.internal`
  instead of `host.docker.internal`, and bind-mounted files owned by sub-uids. `docker compose` on the box is the external
  compose provider and prints a notice on stderr on every call: read stdout and the exit code, never treat stderr as failure.
- **One local Supabase stack at a time.** Every agent on the machine shares `127.0.0.1` and the stacks use fixed ports
  (family-hub's access kit 55420-55422). Before starting one, check that none runs
  (`docker ps --format '{{.Names}}' | grep '^supabase_'`); whoever starts a stack stops it, and never stops one they did not start.
- **No CI-to-localhost.** A CI runner on the machine is walled off from loopback and the LAN, so no platform check may
  expect CI to reach a dev stack or a service on the developer's localhost.
- **Destructive container commands are matched in both spellings** (`docker` and `podman`: `system prune -a`,
  `system reset`, `volume rm`, `volume prune`; and `compose down -v` / `--volumes` for `docker compose`, `docker-compose`,
  `podman compose` and `podman-compose`). The shim is still typed `docker` by most people; the patterns do not rely on it.
  The gate's C2 (`checks/destructive.py`) is the authority; `evals/destructive-op-check.sh` is the older local eval: it reads added lines only and matches less (no statement across lines, no column drop).

## Two points that depend on the machine

- **family-hub's firewall proof reads the host.** On rootless Podman its access test calls `sudo -n nft -j list ruleset`
  and requires the host's input chain to drop by default and to expose none of the kit's ports. It passes or fails on
  the machine's own nftables ruleset, so a firewall change on the machine can flip it. It needs passwordless sudo for that one
  command and `nft` installed.
- **Pixel baselines are per machine.** The visual gate has zero tolerance, so a screenshot baseline recorded on one OS
  or machine is not comparable with one from another. Record and compare on the same machine. WebKit tests also need
  the WebKit browser downloaded for Playwright on that machine (`playwright install webkit`).
