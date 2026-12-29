# deployments

What runs in the cluster of **Chance**, as files. Argo CD in the cluster reads this repository and makes the cluster
match it: a version that is written here runs a few minutes later, and a change made by hand in the cluster is undone.

```
apps/              one Argo CD application per service and third-party part (a small Helm chart)
  values.yaml      which services there are, the public name, versions of the third-party parts
  versions/        <service>.yaml: the commit and the image that run; written by the pipeline of the service
argocd/            Argo CD itself: installation, settings, the root application
functions/         what runs outside the cluster, on Azure Functions: the commit of the audit export
scripts/           what the workflows do; each runs from a laptop too
tests/             tries what is only used on a bad day
.github/workflows/ check, rollout, cluster, function
```

There are no secrets here. The repository is public, like the charts it points to, so Argo CD needs no login for either.

## How a version gets into the cluster

1. A merge in the repository of a service runs its tests and builds the image once.
2. Its pipeline writes the commit and the image digest into `apps/versions/<service>.yaml` here ("Release tenants 1a2b3c4").
3. Argo CD asks Git once a minute. It renders the chart of that commit with those values, applies it, waits until the new
   Pods are ready and runs the smoke test of the chart. The old Pods serve until the new ones are ready, except where only one
   may run at a time: `identity`, `payment-provider`, `market-maker`, `market-data`, `broker` and `database` are away for a
   moment. A service with `canary: true` goes through a [canary](#an-update-begins-with-a-canary) before that.
4. The workflow `rollout` waits for the result. When the version fails, it writes the last one that worked back ("Take back
   tenants 1a2b3c4, 5d6e7f8 runs again") and ends red (ADR-048). One try ends after seven minutes at the latest; a newer
   version waits for that end.
5. Then `rollout` asks the public address, as a visitor would. When that fails and `gateway`, `web` or `identity` came with this
   change, it takes these back too, although they run inside the cluster.

A StatefulSet such as the database's keeps a broken Pod until it is ready, and with it every later version, the one before
included. `rollout` deletes such a Pod as soon as a newer template has come in, after a revert by hand as well; the disk
stays.

While the cluster is off, steps 1 and 2 are all that happens. At the next start the newest versions come in, and `cluster`
takes back the ones that fail. It cannot tell a broken version from one whose neighbour is broken, so with several at once
read the reasons in the run before releasing them again. A commit that has worked before is never taken back.

To go back by hand: revert the commit here in a pull request, or run the pipeline of the service with the older commit. A
database migration is not undone by either, so migrations stay compatible with the version before them.

## An update begins with a canary

`web`, `tenants`, `payments` and `audit` (`canary: true` in `apps/values.yaml`, ADR-075) get a new version in two steps, inside one
sync of Argo CD and with nothing but Kubernetes' own means:

1. One Pod of the new version starts in a Deployment of its own, `<service>-canary`. Its labels are those the Service selects, so
   the Service sends it a share of the real requests: half of them beside one old Pod, a third beside two.
2. A second container in that Pod, the judge, runs the smoke test against it again and again, and for an API also counts its
   answers with 5xx. Kubernetes sends requests only to a Pod whose containers are all ready, and the judge is ready only while
   all is well. So a version that fails the smoke test never gets a user, and one that fails later loses them within seconds.
3. After a minute without a fault the Deployment `<service>` gets the new version, by a rolling update, and the canary goes.
   Otherwise the Deployment is not touched, the sync fails, and `rollout` shows what the judge has said and takes the version
   back in Git.

```bash
kubectl logs -n prod deploy/web-canary -c judge     # while it runs, and after it has failed
```

Not for what runs as one Pod on purpose: `identity`, `payment-provider`, `market-maker`, `broker` and `database`. For a minute a
service has two versions running, which both work through events and jobs. A rolling update has that too, only shorter.

## The function outside the cluster

The export of the audit log runs on Azure Functions, so Argo CD does not know it. `functions/audit-export.yaml` names the
commit of the repository `audit-export`; a pull request moves it to a newer one. After the merge the workflow `function`
builds that commit in a job without any login, since npm runs the code of many packages there. A second job, which runs
none of them, deploys the package to the app `chance-audit-export` and asks it from outside: without a token the function
has to refuse, and the page of the application has to be allowed to call it. When that fails, the commit of the last green
run is deployed again and the run ends red; then put the line back too.

None of this needs the cluster. While that is off the function answers as well, but has no log to export. The app itself,
its rights and its capacity come from Terraform (`envs/prod/functions.tf` in `infrastructure`), which has to be applied
before the first run. From a laptop: `bash scripts/function-build.sh packages <commit>`, then
`APPLICATION=https://<public host> bash scripts/function.sh packages <commit>`.

## Switching a function off

A function that misbehaves can be switched off while everything else goes on (ADR-073). Its flag gets a line in
`apps/values.yaml`, through a pull request like any change:

```yaml
  payments:
    flags:
      deposits: off                                                      # for everybody
      withdrawals: { offFor: [0193f1c2-7a4e-7c3b-9d51-2f6a8b0c4e11] }    # for these organizations only
```

`onFor` is the opposite: on for these organizations and off for everybody else, for a new function that only some should
see yet. No Pod restarts; the change is in force about two minutes after the merge. Taking the line out goes back to what
the chart of the service says. Which flags a service has, and what "off" means for each, is in its README.

`check` lists all flags with their states and refuses one without a kind or an owner, and a `release` or `experiment` flag
past its date `expires`; two weeks before, it warns. Such a flag is taken out of the code of its service. When that cannot
wait, a later date in `settings` (`"flags.<flag>.metadata.expires": "2027-03-31"`) lets the pull request through.

## On and off

A node costs money for every hour it runs, and most of the time nobody uses the application (ADR-070). *Actions > cluster >
Run workflow*:

| Action | What happens |
|---|---|
| `on` | starts the cluster, sets the Secrets, installs or updates Argo CD, runs every smoke test once more, waits until all have passed and asks the public address. Four hours later it goes off again |
| `off` | waits for the end of an update of the cluster, makes one backup of all databases, then stops. The disks with the data stay |
| `secrets` | sets the Secrets again after an organization secret has changed, restarts only the services whose values did, and waits until they answer |
| `status` | says whether it runs |

It goes off by itself, in two ways. Four hours after every `on`: the job `stop-later` waits in the environment of that name
(made by Terraform in `infrastructure`), so the run of `on` stays yellow that long. A second `on` meanwhile starts the four
hours anew. Whoever cancels the run of `on` cancels its stop as well, and only the next night stops the cluster. And every night at 22:17 UTC, and twice more in case GitHub has skipped a run. These runs come hours late, the
last one in the middle of the morning, so they leave a cluster alone that was started in the last four hours and has a stop
of its own.
With the repository variable `KEEP_RUNNING_UNTIL` (a date, `2027-01-31`) neither stops it before the evening of that day.
A stop that Azure refuses is asked for again, three times in all.
GitHub stops scheduled runs in a repository where nothing has happened for 60 days, so before a longer break look at the
cluster once more. After an `off` Azure wants 15 to 30 minutes before the next `on`; earlier it may refuse.

A backup that fails does not keep the cluster running, since the disk with the data stays anyway, but the run ends red.
It also ends red when Azure does not confirm the stop: then look in the Azure portal, since nodes that still run cost money.

GitHub mails a failed run only to whoever started it, and the clock or the App has no mailbox. So a failed release, start or
stop opens an issue here that is assigned to both of us (`scripts/tell.sh`). The next failure of the same kind is a comment on
it, until somebody closes it.

## Secrets

`cluster` makes a Kubernetes Secret `<service>-env` from each of these organization secrets, lines of `KEY=value`; the
README of the service lists its keys. They are visible to this repository only.

| Organization secret | Secret | Namespace |
|---|---|---|
| `DATABASE_ENV` | `database-env` | `prod` |
| `IDENTITY_ENV` | `identity-env` | `prod` |
| `TENANTS_ENV`, `PAYMENTS_ENV`, `PAYMENT_PROVIDER_ENV`, `AUDIT_ENV` | `<service>-env` | `prod` |
| `MARKETS_ENV`, `TRADING_ENV`, `MARKET_DATA_ENV`, `MARKET_MAKER_ENV` | `<service>-env` | `prod` |
| `GATEWAY_ENV` | `gateway-env` | `gateway` |
| `OBSERVABILITY_ENV` | `observability-env` | `monitoring` |

One that is not set is skipped. A changed `DATABASE_ENV` restarts nothing: the setup job of the chart runs again and gives
the roles their new passwords; change the `DATABASE_URL` of the service in the same go.

**Some values are read only while a database is empty**, and changing them here does not change what is accepted. A leaked
one stays valid until it is changed by hand, and the new one is refused until then. The run warns when one of them changes:

| Value | Where to change it first |
|---|---|
| In `IDENTITY_ENV`: the client secrets, the mail login, the Google client, the passwords of the administrators | Keycloak's admin console (see the README of `identity`) |
| In `DATABASE_ENV`: `POSTGRES_PASSWORD` | PostgreSQL (see the README of `database`) |

A client secret then goes into `IDENTITY_ENV` and into the secret of the service that uses it, followed by `secrets`.

Also needed: `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` and the variable `AZURE_CLIENT_ID` (Terraform, repository
`infrastructure`), the variable `PUBLIC_HOST`, and for the release App the variable `RELEASE_APP_CLIENT_ID` and the secret
`RELEASE_APP_KEY`.

## Who may do what

- **The release App** writes into this repository and nowhere else. The pipelines of the services use it, and `rollout`
  when it takes a version back. It alone may write to `main` without a pull request.
- **People** change things through a pull request whose `check` has passed.
- **This repository alone** can log in to Azure, from `main`, in the environment `production`. In Azure it may read, start
  and stop the cluster and bring code to the function app, nothing else, but the access it reads makes it administrator inside the cluster, the Secrets included. The
  service repositories have no login. Their key of the release App can change any file here, though, so whoever can push
  a branch to one of them is trusted with the cluster too.
- **A service** may install nothing cluster-wide and only in its namespaces (`apps/templates/projects.yaml`), whatever its
  chart says. Monitoring and the third-party parts are in a project of their own.

## What cannot be deleted from here

A mistake in Git must not cost data. `database`, `broker` and `observability` have `keepsData` in `apps/values.yaml`:
removing them, or their version file, removes the application and leaves everything it had made. The namespaces and the
definitions of the Gateway API stay as well. A version file that is empty or cannot be read stops the whole chart instead
of counting as "no version".

What a newer chart of these no longer has stays in the cluster too. Argo CD then calls the application "OutOfSync" and
tries again every few minutes, for ever; `await.sh` accepts that and names the objects. Delete them by hand once they are
of no use.

Any other service is removed by deleting its version file.

## The first start

1. The organization secrets and variables above exist, and `infrastructure` is applied.
2. `PUBLIC_HOST` is `<publicName of apps/values.yaml>.<region of the cluster>.cloudapp.azure.com`. Azure gives the public
   address of Traefik that name; it stays when the address changes, and the certificate and the Google login need it to.
3. *cluster > on*. With no version files yet, only Argo CD and the limits of `prod` come up.
4. Run the pipeline of each service on `main` once, or before all this: versions may be written here from the beginning.
   Until `infrastructure` is applied, `rollout` skips them. The order does not matter: a service without its database, its
   broker or its identity provider waits for them.

## Looking at it

```bash
az aks get-credentials --resource-group rso-rg --name rso-cluster
kubectl get applications -n argocd                    # version, synced, healthy
bash scripts/await.sh 60 --look                       # the same, and why something is not ready; it changes nothing
kubectl port-forward service/argocd-server -n argocd 8443:443
```

Argo CD's page is then at <https://localhost:8443>, user `admin`; the password is in the Secret
`argocd-initial-admin-secret`. It has no public address, and a NetworkPolicy keeps every Pod of the cluster away from it:
whoever gets in there can install anything. A port-forward ends inside the Pod, so it passes.

## Changing something

| What | Where |
|---|---|
| A new service | its name in `apps/values.yaml`; `RELEASE_APP_KEY` visible to its repository; `release: true` in its pipeline |
| cert-manager, Traefik, the Gateway API | `platform` in `apps/values.yaml`. Traefik's values are in the repository `gateway`, whose checks render the same version: change both |
| A runtime key of a service, without a restart | `settings` of the service in `apps/values.yaml`. By hand in the cluster it would be undone |
| A feature flag, for everybody or some organizations | `flags` of the service in `apps/values.yaml`, see above |
| Where a service sends its traces | `settings: *traces` in `apps/values.yaml` is Tempo in the namespace `monitoring`. The Pods are replaced once |
| The version of the audit export | `revision` in `functions/audit-export.yaml` |
| The limits of `prod` | the repository `infrastructure`, then its new commit in `platform.limits` |
| Argo CD | version and sha256 in `argocd/install.sh`, settings in `argocd/values.yaml`; `rollout` applies them |

`check` renders every application as Argo CD will, with the charts at their pinned commits, and holds the result against
the Kubernetes schemas. The same from a laptop: `bash scripts/render.sh /tmp/rendered`.

Settings that are there for a reason seen in practice:

- The Pod security level of the namespaces (`apps/templates/namespaces.yaml`): in `prod`, `gateway` and `cert-manager`
  Kubernetes refuses a Pod that may be root, gains rights or sees the machine. A chart that forgets one of these settings
  fails its sync. `monitoring` is open, since Fluent Bit reads the logs from the machine's disk.
- `ServerSideApply`: the definitions of the Gateway API are too large for the annotation that a client-side apply writes.
- The health rule for disks: a disk is made when a Pod first mounts it. The one for the backups is mounted at night, and
  Argo CD would wait for it before it runs the job that makes the services' logins.
- The health rule for routes: one route to a service that is not there would keep the whole gateway "Degraded".
- The health rule for CronJobs: a failed nightly backup would block every new version of the database, the repair too.
- The health rule for ScaledObjects: while KEDA cannot read the backlog, a good version of audit would be taken back.
- `ignoreDifferences` of cert-manager: AKS changes its webhook, and Argo CD would call it "OutOfSync" for ever.
- `retry.limit`: enough tries for the seven minutes one version gets. Once a try has ended, Argo CD never repeats it by
  itself; at a start of the cluster `await.sh` asks for another. The tries keep the version they began with, so `rollout`
  waits fifteen minutes, longer than two of them.
- A version that changes only its smoke test looks "Synced" to Argo CD, so nothing would run. `await.sh` asks for a sync
  then.

Argo CD checks no checksum of the charts of cert-manager and Traefik; their versions are pinned, their content is not.
