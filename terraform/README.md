# Deploying

Terraform owns the hostname the Worker answers on. `wrangler` deploys the
Worker itself (see `.github/workflows/deploy.yml`) and runs local development.

Everything below assumes you're in the flake shell (`nix develop`, or `direnv
allow` once).

## One-time setup

### 1. A Cloudflare API token

Create one at **My Profile → API Tokens → Create Token → Custom token** with:

| Scope | Permission |
| --- | --- |
| Account · Workers Scripts | Edit |
| Account · Workers R2 Storage | Edit |
| Account · Account Settings | Read |
| Zone · Workers Routes | Edit |
| Zone · Zone | Read |
| Zone · DNS | Edit |

Restrict the zone scopes to `integratn.tech`.

For the integratn account this is the `infra-repo` token, kept in 1Password,
vault `homelab`, item `inra-repo-cloudflare-api-token` (the spelling is the
item's), in a section named `tofu`, field `api_token`. The configuration reads it with the 1Password provider, so it is
never in the environment or on disk. On a laptop, set `OP_ACCOUNT` to the
account and the 1Password app approves each run.

### 2. Where the state and the runs live

Plans and applies run in Terrakube, in the homelab cluster
(`https://terrakube.cluster.integratn.tech`, organization `integratn`,
workspace `mexican-train`). Terrakube keeps the state and reads the token
through 1Password Connect. The workspace holds `account_id`, `zone_id` and
`hostname` as Terraform variables, so there is no `terraform.tfvars` to fill in
for a remote run.

The state moved there from the R2 bucket `mexican-train-tfstate` on
2026-12-28; that object is kept as a backup. To plan from a laptop against the
same state:

```bash
terraform login terrakube-api.cluster.integratn.tech
terraform -chdir=terraform init
```

## Deploying

From the repo root, so the bundle is rebuilt first:

```bash
npm run tf:plan     # build + plan
npm run tf:apply    # build + apply
```

`npm run build` bundles `worker/index.js` (and everything it imports from
`server/`) into `dist/worker.js` with esbuild. Terraform hashes that file, so a
source change is what triggers a new deploy.

## Notes

- **Durable Object migrations.** `migrations.new_tag` in `main.tf` is `v1`. If
  you ever rename or delete `RoomDO`, bump the tag and add the matching
  `renamed_classes` / `deleted_classes` entry — Cloudflare rejects a migration
  whose tag doesn't advance.
- **State locking** is Terrakube's: a workspace runs one job at a time.
- **The assets upload** is done by the provider: it hashes `public/`, runs the
  upload session, and attaches the result to the script. No manual JWT.
- Terraform and wrangler both know how to deploy this Worker. Pick one — if you
  `wrangler deploy` over a Terraform-managed script, the next `terraform apply`
  will want to put its own version back. `wrangler` here is for local dev and
  for creating the R2 bucket.
- **Local dev state is version-specific.** If you ever run a different wrangler
  than the flake's, `rm -rf .wrangler` — workerd refuses to open a state DB
  written by a newer build.
