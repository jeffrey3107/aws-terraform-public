# Run once, from your own computer. Lets this repository's workflow build and destroy the demo in AWS
# without any stored AWS key, and limits it to things named agent-control-demo.

terraform {
  required_version = ">= 1.5.7"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.75" }
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = var.name } }
}

variable "name" {
  type    = string
  default = "agent-control-demo"
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "github_repo" {
  type        = string
  description = "What GitHub calls this repository when it signs in to AWS, for example repo:owner@123/aws-terraform@456. README.md shows how to get it."
}

data "aws_caller_identity" "current" {}

locals {
  account = data.aws_caller_identity.current.account_id
  arn     = "arn:aws:bedrock-agentcore:${var.region}:${local.account}"
  engine  = "${local.arn}:policy-engine/${replace(var.name, "-", "_")}"
  secrets = "arn:aws:secretsmanager:${var.region}:${local.account}:secret:${var.name}/*"
  role    = "arn:aws:iam::${local.account}:role/${var.name}-gateway"
}

# ---------- Where Terraform remembers what it built ----------

resource "aws_s3_bucket" "state" {
  bucket = "${var.name}-state-${local.account}"
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_public_access_block" "state" {
  bucket                  = aws_s3_bucket.state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------- GitHub's sign-in ----------

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

# Only this repository, and only its main branch.
data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${var.github_repo}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "github" {
  name               = "github-${var.name}" # Does not match the names it may change, so it cannot change itself.
  assume_role_policy = data.aws_iam_policy_document.trust.json
}

# The most the gateway's role may ever do, whatever policy the workflow gives it.
data "aws_iam_policy_document" "boundary" {
  statement {
    actions = [
      "bedrock-agentcore:GetResourceApiKey",
      "bedrock-agentcore:GetResourceOauth2Token",
      "bedrock-agentcore:GetWorkloadAccessToken",
      "bedrock-agentcore:GetWorkloadAccessTokenForJWT",
    ]
    resources = [
      "${local.arn}:workload-identity-directory/default",
      "${local.arn}:workload-identity-directory/default/workload-identity/${var.name}-*",
      "${local.arn}:token-vault/default",
      "${local.arn}:token-vault/default/apikeycredentialprovider/${var.name}-*",
      "${local.arn}:token-vault/default/oauth2credentialprovider/${var.name}-*",
    ]
  }
  statement {
    actions = [
      "bedrock-agentcore:AuthorizeAction",
      "bedrock-agentcore:GetPolicyEngine",
      "bedrock-agentcore:PartiallyAuthorizeActions",
    ]
    resources = ["${local.arn}:gateway/${var.name}-*", "${local.engine}-*"]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.secrets]
  }
}

resource "aws_iam_policy" "boundary" {
  name   = "${var.name}-boundary"
  policy = data.aws_iam_policy_document.boundary.json
}

data "aws_iam_policy_document" "github" {
  statement {
    sid       = "StateFiles"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${aws_s3_bucket.state.arn}/base.tfstate", "${aws_s3_bucket.state.arn}/demo.tfstate"]
  }
  statement {
    sid       = "StateBucket"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.state.arn]
  }
  statement {
    sid       = "CreateOnly" # AWS cannot limit these by name.
    actions   = ["bedrock-agentcore:CreateGateway", "bedrock-agentcore:CreatePolicyEngine"]
    resources = ["*"]
  }
  statement {
    sid = "Gateway"
    actions = [
      "bedrock-agentcore:CreateGatewayTarget",
      "bedrock-agentcore:DeleteGateway",
      "bedrock-agentcore:DeleteGatewayTarget",
      "bedrock-agentcore:GetGateway",
      "bedrock-agentcore:GetGatewayTarget",
      "bedrock-agentcore:ListGatewayTargets",
      "bedrock-agentcore:ListTagsForResource",
      "bedrock-agentcore:SynchronizeGatewayTargets",
      "bedrock-agentcore:TagResource",
      "bedrock-agentcore:UntagResource",
      "bedrock-agentcore:UpdateGateway",
      "bedrock-agentcore:UpdateGatewayTarget",
    ]
    resources = ["${local.arn}:gateway/${var.name}-*"]
  }
  statement {
    sid = "AgentRules"
    actions = [
      "bedrock-agentcore:CreatePolicy",
      "bedrock-agentcore:DeletePolicy",
      "bedrock-agentcore:DeletePolicyEngine",
      "bedrock-agentcore:GetPolicy",
      "bedrock-agentcore:GetPolicyEngine",
      "bedrock-agentcore:ListTagsForResource",
      "bedrock-agentcore:UpdatePolicy",
      "bedrock-agentcore:UpdatePolicyEngine",
    ]
    resources = ["${local.engine}-*"]
  }
  statement {
    sid       = "CheckRulesAgainstGateway" # AWS uses InvokeGateway to look up tool names. Calls still need an Auth0 token.
    actions   = ["bedrock-agentcore:InvokeGateway", "bedrock-agentcore:ManageResourceScopedPolicy"]
    resources = ["${local.arn}:gateway/${var.name}-*"]
  }
  statement {
    sid = "SignInConnections"
    actions = [
      "bedrock-agentcore:CreateOauth2CredentialProvider",
      "bedrock-agentcore:CreateWorkloadIdentity",
      "bedrock-agentcore:DeleteOauth2CredentialProvider",
      "bedrock-agentcore:DeleteWorkloadIdentity",
      "bedrock-agentcore:GetOauth2CredentialProvider",
      "bedrock-agentcore:GetTokenVault",
      "bedrock-agentcore:GetWorkloadIdentity",
      "bedrock-agentcore:ListTagsForResource",
      "bedrock-agentcore:TagResource",
      "bedrock-agentcore:UntagResource",
      "bedrock-agentcore:UpdateOauth2CredentialProvider",
      "bedrock-agentcore:UpdateWorkloadIdentity",
    ]
    resources = [
      "${local.arn}:token-vault/default",
      "${local.arn}:token-vault/default/oauth2credentialprovider/${var.name}-*",
      "${local.arn}:workload-identity-directory/default",
      "${local.arn}:workload-identity-directory/default/workload-identity/${var.name}-*",
    ]
  }
  statement {
    sid = "ModelKeyConnection"
    actions = [
      "bedrock-agentcore:CreateApiKeyCredentialProvider",
      "bedrock-agentcore:DeleteApiKeyCredentialProvider",
      "bedrock-agentcore:GetApiKeyCredentialProvider",
      "bedrock-agentcore:ListTagsForResource",
      "bedrock-agentcore:TagResource",
      "bedrock-agentcore:UntagResource",
      "bedrock-agentcore:UpdateApiKeyCredentialProvider",
    ]
    resources = [
      "${local.arn}:token-vault/default",
      "${local.arn}:token-vault/default/apikeycredentialprovider/${var.name}-*",
    ]
  }
  statement {
    sid       = "UseTokenVault" # AWS asks for this when adding a connection, even if the vault exists.
    actions   = ["bedrock-agentcore:CreateTokenVault"]
    resources = ["${local.arn}:token-vault/default"]
  }
  statement {
    sid       = "CheckStoredSecrets" # Google's and Claude's.
    actions   = ["secretsmanager:DescribeSecret", "secretsmanager:GetSecretValue"]
    resources = [local.secrets]
  }
  statement {
    sid = "GatewayRole"
    actions = [
      "iam:DeleteRole",
      "iam:GetRole",
      "iam:GetRolePolicy",
      "iam:ListAttachedRolePolicies",
      "iam:ListInstanceProfilesForRole",
      "iam:ListRolePolicies",
      "iam:TagRole",
      "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy",
    ]
    resources = [local.role]
  }
  statement {
    sid       = "GatewayRoleWithinBoundary"
    actions   = ["iam:CreateRole", "iam:DeleteRolePolicy", "iam:PutRolePolicy"]
    resources = [local.role]
    condition {
      test     = "StringEquals"
      variable = "iam:PermissionsBoundary"
      values   = [aws_iam_policy.boundary.arn]
    }
  }
  statement {
    sid       = "GiveRoleToGateway"
    actions   = ["iam:PassRole"]
    resources = [local.role]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["bedrock-agentcore.amazonaws.com"]
    }
  }
}

resource "aws_iam_role_policy" "github" {
  name   = "build-and-destroy"
  role   = aws_iam_role.github.id
  policy = data.aws_iam_policy_document.github.json
}

output "github_variables" {
  description = "Repository variables the workflow reads. None is secret."
  value = {
    AWS_ROLE_ARN         = aws_iam_role.github.arn
    STATE_BUCKET         = aws_s3_bucket.state.bucket
    PERMISSIONS_BOUNDARY = aws_iam_policy.boundary.arn
  }
}
