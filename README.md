# valheim-stack

A Valheim dedicated server on AWS, started on demand from Discord and stopped when idle. Everything is CDK or CloudFormation in this repo.

## Stacks

| Stack | Holds | Deployed by |
|---|---|---|
| `ValheimStack` | Prod server launch template, launcher Lambda, EIP | `scripts/deploy.sh prod` |
| `ValheimGammaStack` | Test copy of Prod, deleted after each test | `scripts/gamma-test.sh` |
| `ValheimMonitorStack` | 1-minute monitor, alerts, budget, cost anomaly alert, expiry sweep | `scripts/deploy.sh monitor` |
| `ValheimDataStack` | Saves bucket (retained, termination protection) | `scripts/deploy.sh data` |
| `ValheimAmiStack` | Image Builder pipeline for the server AMI | `scripts/deploy.sh ami` |
| `ValheimIdentity` | Deployer permission set and assignment | Root: `scripts/stack-preview.sh identity` |
| `CDKToolkit` | CDK bootstrap with focused exec policies | Root: `scripts/stack-preview.sh bootstrap` |

## Change path

Branch, edit, `cdk diff`, Gamma test, Prod deploy, then `scripts/pr.sh` to squash-merge.

## Scripts

| Script | Runs as | Does |
|---|---|---|
| `deploy.sh gamma\|prod\|monitor\|data\|ami` | deployer | Diff, stop on replace or remove, deploy. Prod, data and ami ask y/N. |
| `gamma-test.sh [--hold] [--max N] [--ttl N]` | deployer | Deploy Gamma, start a server, wait for Online, stop it, destroy |
| `gamma-watch.sh [--prod] [seconds]` | deployer | Watch stack, servers and EIP |
| `start-server.sh gamma\|prod` | deployer | Start a server through the launcher |
| `monitor-logs.sh [-f] [minutes]` | deployer | Monitor ALERT and ERROR lines |
| `server-log.sh [gamma\|prod] [id] [lines]` | deployer | End of an uploaded game log |
| `ami-build.sh` | deployer | Build a new AMI, point both configs at it |
| `pr.sh "Title" body.md` | deployer | Open a PR, squash-merge, clean up branches |
| `after-merge.sh [new-branch]` | deployer | Back to main after a merged PR |
| `leftovers.sh` | either | Read-only: valheim pieces in no stack |
| `stack-preview.sh bootstrap\|identity [--import ID JSON]` | Root | Build and show a change set |
| `stack-apply.sh bootstrap\|identity NAME` | Root | Apply a change set after y/N |
| `ami-cleanup.sh [--apply]` | Root | Delete AMIs nothing uses (dry run by default) |

`userdata-baked.sh` is the server boot script, filled in by `ValheimStack`.

## Bootstrap (Root only)

The CDK exec role uses the focused policies in `bootstrap/template.yaml`. Never run `cdk bootstrap` without `--template`; the default attaches AdministratorAccess.

~~~
npx cdk bootstrap aws://034362040529/us-west-2 --template bootstrap/template.yaml
~~~
