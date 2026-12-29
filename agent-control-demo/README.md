# Agent control demo infrastructure

| Folder | What it builds | When it changes |
|---|---|---|
| `github` | Terraform's record of what it built, and GitHub's limited access to AWS | Once, from the administrator's computer |
| `base` | Sign-in, the Google and Claude connections, the gateway and the policy engine | Rarely. Stays up between demos |
| `demo` | The calendar tools, and the rule that allows them | Built before a demo, destroyed after it |
| `tools` | The calendar tool definition that `demo` gives the gateway | With `demo` |

## Set up once

You need Terraform 1.5.7 or later, an AWS account, and **demo accounts, not work or personal ones**, for Google and Auth0. The chatbot can share an Auth0 tenant with other projects: it only adds its own items there. The Claude app cannot, because it needs a setting that covers the whole tenant.

**1. Google.** In a new Google Cloud project:
- Enable the Google Calendar API.
- Set up the OAuth consent screen as External, in testing mode. Add the demo Google account as a test user, add the scope `https://www.googleapis.com/auth/calendar.events.owned`, and add `bedrock-agentcore.us-east-1.amazonaws.com` as an authorized domain.
- Create an OAuth client of type Web application. Leave the redirect URI empty for now.

**2. AWS.** In Secrets Manager, in us-east-1, store a new secret of type "Other", with the key `client_secret` and the Google client secret as its value. Name it `agent-control-demo/google`. Store the gateway's own Claude key the same way, with the key `api_key` and the name `agent-control-demo/claude`. Create that key in its own Claude workspace with a monthly spend limit. Doing this by hand keeps the values out of Terraform's state file.

**3. Auth0.** Create a Machine to Machine application for Terraform. Authorize it for the Management API with read, create, update and delete on `clients`, `resource_servers` and `connections`. For the Claude app, add read and update on `tenant_settings`. These permissions cover the whole tenant, so in a shared one, check that the plan in step 4 only adds items, and delete this application when you finish with the demo.

**4. Let GitHub build it.** GitHub runs Terraform, so no AWS key or Auth0 secret is kept on your computer. Push this repository to a **private** one. In the public copy, first move `deploy-workflow.example.yml` from this folder to `.github/workflows/agent-control-demo.yml`. Its logs show account details, so do not run it in a public repository. Then create the one-time AWS access from your own computer. It lets only this repository's `main` branch sign in to AWS, and only change or delete things named `agent-control-demo`.

```bash
gh api repos/OWNER/aws-terraform/actions/oidc/customization/sub --jq .sub_claim_prefix
```

```bash
terraform -chdir=agent-control-demo/github init && terraform -chdir=agent-control-demo/github apply -var github_repo=VALUE_FROM_ABOVE
```

In the repository's Settings, under Secrets and variables, then Actions, add:

| Kind | Name | Value |
|---|---|---|
| Secret | `AUTH0_CLIENT_SECRET` | The `terraform` application's secret |
| Variable | `AUTH0_DOMAIN`, `AUTH0_CLIENT_ID` | The same application's domain and client ID |
| Variable | `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET_ARN`, `CLAUDE_KEY_SECRET_ARN` | From steps 1 and 2 |
| Variable | `AWS_ROLE_ARN`, `STATE_BUCKET`, `PERMISSIONS_BOUNDARY` | Printed by the command above |

Then open Actions, choose **Agent control demo**, and click **Run workflow** with `base` and `plan`. Read the plan, then run it again with `base` and `build`. A build stops if it would delete anything. The first build pauses for 75 seconds so AWS can apply a new permission.

**5. Set up the Claude app (optional).** Skip this in a shared tenant. GitHub's access does not cover it yet, so run it from your computer with `terraform.tfvars` filled in from the example, and with `AUTH0_DOMAIN`, `AUTH0_CLIENT_ID` and `AUTH0_CLIENT_SECRET` set in your terminal.

- Uncomment `claude_connector`, then run the command below. This creates the Claude and portal applications and changes the tenant's default audience.
- In Auth0, open the `agent-control-demo portal` application and copy its client secret.
- In Secrets Manager, store it as in step 2, with the same key `client_secret`. Name it `agent-control-demo/auth0-portal`.
- Uncomment `auth0_portal`. Fill in the printed `portal_client_id` and the new secret's ARN. Then run the command again to create the consent portal.

```bash
terraform -chdir=agent-control-demo/base init -backend-config="bucket=STATE_BUCKET" && terraform -chdir=agent-control-demo/base apply
```

**6. Finish the connections.**
- Add the printed `google_redirect_uri` to the Google OAuth client.
- In Auth0, open Authentication, then Database, then `agent-control-demo-users`, and turn on **Disable Sign Ups**. Without this, anyone could create an account. Terraform does not check it.
- In Auth0, create the demo user in the `agent-control-demo-users` database.
- In Auth0, open each `agent-control-demo` application (chatbot, and claude and portal if you did step 5) and check that this database is the only connection turned on. Otherwise people outside your user list could sign in.
- Set up the chatbot, as its own [README](https://github.com/jeffrey3107/agent-control-demo#set-up-once) describes.

## Run a demo

In GitHub, open Actions, choose **Agent control demo**, and run it with `demo` and `build`. When finished, run it with `demo` and `destroy`. This removes the calendar tools, so neither the chatbot nor Claude can do anything. The gateway address and the sign-in settings stay.

The chatbot reads its settings from the `demo` stack. Its README has the command.

## Remove everything

Remove the connector in Claude. In the chatbot's repository, run `uv run python -m app.killswitch resume`, because a stop left in place blocks the removal. In GitHub, run the workflow with `demo` and `destroy`, then `base` and `destroy`. `destroy` deletes without asking, so run `preview-destroy` first to see the list. Then remove GitHub's access from your computer. AWS refuses to delete the state bucket until you empty it. Last, delete the stored secrets and the Auth0 `terraform` application by hand.

```bash
terraform -chdir=agent-control-demo/github destroy -var github_repo=VALUE_FROM_STEP_4
```

Run every command from the top of the repository.

## Known limits

- Anyone who can push to `main` can use the workflow's AWS and Auth0 access. Keep the repository that deploys private, with no one else able to push.
- The Auth0 access covers the whole tenant, not only this demo.
- The state of `agent-control-demo/github` is a local file, so keep that folder.
