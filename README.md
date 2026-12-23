# deployments

What runs in the cluster of **Chance**, as files. Argo CD in the cluster reads this repository and makes the cluster
match it: a version that is written here runs a few minutes later, and a change made by hand in the cluster is undone.

```
apps/              one Argo CD application per service and third-party part (a small Helm chart)
  values.yaml      which services there are, the public name, versions of the third-party parts
  versions/        <service>.yaml: the commit and the image that run; written by the pipeline of the service
argocd/            Argo CD itself: installation, settings, the root application
scripts/           what the workflows do; each runs from a laptop too
.github/workflows/ check
```

There are no secrets here. The repository is public, like the charts it points to, so Argo CD needs no login for either.

## How a version gets into the cluster

1. A merge in the repository of a service runs its tests and builds the image once.
2. Its pipeline writes the commit and the image digest into `apps/versions/<service>.yaml` here ("Release tenants 1a2b3c4").
3. Argo CD asks Git once a minute. It renders the chart of that commit with those values, applies it, waits until the new Pods are ready and runs the
   smoke test of the chart. The old Pods serve until the new ones are ready. One try ends after five minutes at the latest.

To go back, revert the commit here in a pull request, or run the pipeline of the service with the older commit. A database
migration is not undone by either, so migrations stay compatible with the version before them.

## Who may do what

- **The release App** writes into this repository and nowhere else. The pipelines of the services use it.
- **People** change things through a pull request whose `check` has passed.
- **A service** may install nothing cluster-wide and only in its namespaces (`apps/templates/projects.yaml`), whatever its
  chart says. Monitoring and the third-party parts are in a project of their own.

## Looking at it

```bash
kubectl get applications -n argocd                    # version, synced, healthy
kubectl port-forward service/argocd-server -n argocd 8443:443
```

Argo CD's page is then at <https://localhost:8443>, user `admin`; the password is in the Secret
`argocd-initial-admin-secret`. It has no public address.

## Changing something

| What | Where |
|---|---|
| A new service | its name in `apps/values.yaml`; `RELEASE_APP_KEY` visible to its repository; `release: true` in its pipeline |
| cert-manager, Traefik, the Gateway API | `platform` in `apps/values.yaml`. Traefik's values are in the repository `gateway`, whose checks render the same version: change both |
| The limits of `prod` | the repository `infrastructure`, then its new commit in `platform.limits` |
| Argo CD | version and sha256 in `argocd/install.sh`, settings in `argocd/values.yaml`; `bash argocd/install.sh` applies them |

Deleting the version file of a service removes it.

`check` renders every application as Argo CD will, with the charts at their pinned commits, and holds the result against
the Kubernetes schemas. The same from a laptop: `bash scripts/render.sh /tmp/rendered`.
