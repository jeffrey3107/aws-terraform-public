# Infrastructure

How my projects are built and run, one folder for each project. This is the public copy of a private repository. Deployments run from the private one, because their logs show live account details. The workflow is here as [an example](agent-control-demo/deploy-workflow.example.yml).

| Repository | What it holds |
|---|---|
| **aws-terraform-public** (this one) | Infrastructure for every project |
| [aws-images](https://github.com/jeffrey3107/aws-images) | How container images are built |
| [agent-control-demo](https://github.com/jeffrey3107/agent-control-demo) | An AI agent on Amazon Bedrock AgentCore with rules and a kill switch |
| [powerops-dcim](https://github.com/jeffrey3107/powerops-dcim) | A simulated data center management app |

## What is here

| Folder | What it builds | Tool |
|---|---|---|
| `agent-control-demo/github` | Terraform's state bucket, and GitHub's limited access to AWS | Terraform |
| `agent-control-demo/base` | Auth0 sign-in, the Google and Claude connections, the gateway and the policy engine | Terraform |
| `agent-control-demo/demo` | The calendar tools, and the rules that allow them. Built before a demo, destroyed after it | Terraform |
| `powerops-dcim` | SQL Server, RabbitMQ and the app, on one computer | Docker Compose |

## How it is kept safe

- **No stored AWS key.** GitHub signs in to AWS with OIDC, only from the private repository's `main` branch.
- **Limited access.** The deployment role can change or delete only things named after its project. A few create actions are wider, because AWS cannot limit them by name. A permissions boundary caps what the roles it makes may do.
- **Separate state.** The `base` and `demo` stacks have their own state files, so removing the calendar tools does not touch sign-in.
- **Secrets stay out of state.** Google and Claude secrets are put in AWS Secrets Manager by hand. Terraform gets only their address.
- **Builds cannot delete.** The deployment workflow stops a build if its plan would delete anything.

## Use it

For PowerOps, follow [its README](https://github.com/jeffrey3107/powerops-dcim#run-it-in-containers). For the agent demo, follow [its setup steps](agent-control-demo#set-up-once). You need your own AWS, Auth0 and Google accounts, and AWS may charge you.

## Checks

Every push checks that the Terraform is formatted and valid, that the Compose file is valid, and that the calendar tools cannot delete, edit or invite. The checks have no access to AWS or Auth0.
