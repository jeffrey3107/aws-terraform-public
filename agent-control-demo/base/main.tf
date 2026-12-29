# Stays up between demos. Holds what would otherwise need manual work on every rebuild: the Auth0
# setup, the Google connection, the gateway address Claude is given, and the approval page.
# With the demo stack destroyed, the gateway here has no tools.

terraform {
  required_version = ">= 1.5.7"
  required_providers {
    aws   = { source = "hashicorp/aws", version = "~> 6.75" }
    awscc = { source = "hashicorp/awscc", version = "~> 1.112" } # Only for the consent portal.
    auth0 = { source = "auth0/auth0", version = "~> 1.66" }
  }

  backend "s3" { # The bucket name is given to "terraform init".
    key    = "base.tfstate"
    region = "us-east-1"
  }
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = var.name } }
}

# For the gateway and its rules. Tagging one while creating it needs permission to tag every one in the account.
provider "aws" {
  alias  = "untagged"
  region = var.region
}

provider "awscc" {
  region = var.region
}

# Reads AUTH0_DOMAIN, AUTH0_CLIENT_ID and AUTH0_CLIENT_SECRET from the environment.
provider "auth0" {}

variable "name" {
  type    = string
  default = "agent-control-demo"
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "app_url" {
  type        = string
  default     = "http://localhost:8100"
  description = "Where the chatbot runs."
}

variable "permissions_boundary" {
  type        = string
  description = "Limits what the gateway's role can ever do. Printed by the github stack."
}

variable "auth0_domain" {
  type        = string
  description = "For example dev-example.us.auth0.com, with no https://."
}

variable "claude_connector" {
  type        = bool
  default     = false
  description = "Also set up sign-in for the Claude app. Changes a setting for the whole Auth0 tenant, so only turn it on in a tenant nothing else uses."
}

variable "auth0_portal" {
  type        = object({ client_id = string, secret_arn = string })
  default     = null
  description = "The portal's Auth0 application, and the secret holding its {\"client_secret\": \"...\"}. Needs claude_connector. Set after the apply that creates the application."
}

variable "google_client_id" {
  type = string
}

variable "google_client_secret_arn" {
  type        = string
  description = "Secrets Manager secret holding {\"client_secret\": \"...\"}. Created by hand so the value never enters Terraform state."
}

variable "claude_key_secret_arn" {
  type        = string
  description = "Secrets Manager secret holding {\"api_key\": \"...\"}, the Claude key only the gateway uses. Also created by hand."
}

locals {
  account = split(":", aws_bedrockagentcore_oauth2_credential_provider.google.credential_provider_arn)[4]
  arn     = "arn:aws:bedrock-agentcore:${var.region}:${local.account}"

  # AgentCore compares this text between the gateway and the portal, so both must use this one value.
  discovery_url = "https://${var.auth0_domain}/.well-known/openid-configuration"

  # AWS's documents show the portal address both with and without https://, so accept either.
  portal_url = var.auth0_portal == null ? null : "https://${trimsuffix(trimprefix(awscc_bedrockagentcore_consent_portal.this[0].portal_url, "https://"), "/")}"
}

# ---------- Sign-in ----------

# Claude names the gateway in OAuth's "resource" field, which Auth0 ignores in this mode. Without a
# default audience Auth0 would then issue a token the gateway cannot read. This affects the whole
# tenant, so it happens only when claude_connector is on.
resource "auth0_tenant" "this" {
  count                      = var.claude_connector ? 1 : 0
  default_audience           = auth0_resource_server.gateway.identifier
  resource_parameter_profile = "audience"
}

resource "auth0_resource_server" "gateway" {
  name           = "${var.name} gateway"
  identifier     = "https://${var.name}/gateway"
  signing_alg    = "RS256"
  token_lifetime = 600 # Ten minutes, so a stolen token is useful only briefly.

  allow_offline_access                            = var.claude_connector # Only Claude's application may use it, below.
  skip_consent_for_verifiable_first_party_clients = true

  enforce_policies = true # A token carries only the permissions its person was given in Auth0.
}

# Given to people by hand in Auth0. The demo stack's rules read it from the sign-in token.
resource "auth0_resource_server_scopes" "gateway" {
  resource_server_identifier = auth0_resource_server.gateway.identifier
  scopes {
    name        = "model:advanced"
    description = "Use the advanced AI model"
  }
}

resource "auth0_client" "chatbot" {
  name                = "${var.name} chatbot"
  app_type            = "regular_web"
  oidc_conformant     = true
  is_first_party      = true
  grant_types         = ["authorization_code"]
  callbacks           = ["${var.app_url}/auth/callback"]
  allowed_logout_urls = [var.app_url]

  jwt_configuration { alg = "RS256" }
}

# Claude's web, desktop and mobile apps. They renew the ten-minute token themselves, for up to a day.
resource "auth0_client" "claude" {
  count           = var.claude_connector ? 1 : 0
  name            = "${var.name} claude"
  app_type        = "regular_web"
  oidc_conformant = true
  is_first_party  = true
  grant_types     = ["authorization_code", "refresh_token"]
  callbacks       = ["https://claude.ai/api/mcp/auth_callback"]

  jwt_configuration { alg = "RS256" }

  refresh_token {
    rotation_type       = "rotating"
    expiration_type     = "expiring"
    token_lifetime      = 86400
    idle_token_lifetime = 43200
    leeway              = 30
  }
}

# The page where people approve Google.
resource "auth0_client" "portal" {
  count           = var.claude_connector ? 1 : 0
  name            = "${var.name} portal"
  app_type        = "regular_web"
  oidc_conformant = true
  is_first_party  = true
  grant_types     = ["authorization_code"]
  callbacks       = local.portal_url == null ? [] : ["${local.portal_url}/callback"]

  jwt_configuration { alg = "RS256" }
}

# The user list. Turn off public sign-up by hand (README.md, step 6): changing it here would need Auth0
# access to every connection's settings, which in a shared tenant includes other projects'.
resource "auth0_connection" "users" {
  name     = "${var.name}-users"
  strategy = "auth0"
  options {
    disable_signup         = true
    brute_force_protection = true
  }

  lifecycle { ignore_changes = [options] }
}

resource "auth0_connection_clients" "users" {
  connection_id   = auth0_connection.users.id
  enabled_clients = concat([auth0_client.chatbot.id], auth0_client.claude[*].id, auth0_client.portal[*].id)
}

# ---------- Google ----------

resource "aws_bedrockagentcore_oauth2_credential_provider" "google" {
  name                       = "${var.name}-google"
  credential_provider_vendor = "GoogleOauth2"

  oauth2_provider_config {
    google_oauth2_provider_config {
      client_id            = var.google_client_id
      client_secret_source = "EXTERNAL"
      client_secret_config {
        secret_id = var.google_client_secret_arn
        json_key  = "client_secret"
      }
    }
  }
}

# ---------- Claude ----------

# The gateway adds this key to model calls, so the chatbot never holds one.
resource "aws_bedrockagentcore_api_key_credential_provider" "claude" {
  name                  = "${var.name}-claude"
  api_key_secret_source = "EXTERNAL"
  api_key_secret_config {
    secret_id = var.claude_key_secret_arn
    json_key  = "api_key"
  }
}

# ---------- Gateway ----------

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["${local.arn}:gateway/${var.name}-*"]
    }
  }
}

# The gateway may fetch a user's own Google token and the Claude key, and nothing else.
data "aws_iam_policy_document" "gateway" {
  statement {
    actions = ["bedrock-agentcore:GetWorkloadAccessToken", "bedrock-agentcore:GetWorkloadAccessTokenForJWT"]
    resources = [
      "${local.arn}:workload-identity-directory/default",
      "${local.arn}:workload-identity-directory/default/workload-identity/${var.name}-*",
    ]
  }
  statement {
    actions = ["bedrock-agentcore:GetResourceOauth2Token"]
    resources = [
      "${local.arn}:workload-identity-directory/default",
      "${local.arn}:workload-identity-directory/default/workload-identity/${var.name}-*",
      "${local.arn}:token-vault/default",
      aws_bedrockagentcore_oauth2_credential_provider.google.credential_provider_arn,
    ]
  }
  statement {
    actions = ["bedrock-agentcore:GetResourceApiKey"]
    resources = [
      "${local.arn}:workload-identity-directory/default",
      "${local.arn}:workload-identity-directory/default/workload-identity/${var.name}-*",
      "${local.arn}:token-vault/default",
      aws_bedrockagentcore_api_key_credential_provider.claude.credential_provider_arn,
    ]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.google_client_secret_arn, var.claude_key_secret_arn]
  }
  statement {
    actions   = ["bedrock-agentcore:GetPolicyEngine"]
    resources = [aws_bedrockagentcore_policy_engine.this.policy_engine_arn]
  }
  statement {
    actions   = ["bedrock-agentcore:AuthorizeAction", "bedrock-agentcore:PartiallyAuthorizeActions"]
    resources = [aws_bedrockagentcore_policy_engine.this.policy_engine_arn, "${local.arn}:gateway/${var.name}-*"]
  }
}

resource "aws_iam_role" "gateway" {
  name                 = "${var.name}-gateway"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary
}

resource "aws_iam_role_policy" "gateway" {
  name   = "gateway"
  role   = aws_iam_role.gateway.id
  policy = data.aws_iam_policy_document.gateway.json
}

# A new permission takes a moment to work, and AWS checks this one while creating the gateway. It once
# refused after 1 second and accepted after 73. This waits only on a first build. After a later change to
# the permissions above, a build may still fail once: run it again.
resource "terraform_data" "permission_wait" {
  provisioner "local-exec" { command = "sleep 75" }
  depends_on = [aws_iam_role_policy.gateway]
}

# Checks every agent action. With no rules in it, everything is refused. The demo stack adds the rule
# that allows the calendar tools, and app/killswitch.py adds the ones that stop them.
resource "aws_bedrockagentcore_policy_engine" "this" {
  provider    = aws.untagged
  name        = replace(var.name, "-", "_") # AWS does not allow hyphens here.
  description = "What the agent may do"
}

resource "aws_bedrockagentcore_gateway" "this" {
  provider = aws.untagged

  name          = var.name
  role_arn      = aws_iam_role.gateway.arn
  protocol_type = "MCP"

  # Every call must carry an unexpired Auth0 token issued for this gateway.
  authorizer_type = "CUSTOM_JWT"
  authorizer_configuration {
    custom_jwt_authorizer {
      discovery_url    = local.discovery_url
      allowed_audience = [auth0_resource_server.gateway.identifier]
    }
  }

  policy_engine_configuration {
    arn  = aws_bedrockagentcore_policy_engine.this.policy_engine_arn
    mode = "ENFORCE"
  }

  # Both let the gateway answer "the user must approve access first" with a link. Claude shows such
  # links only on the newer one. The chatbot uses the older.
  protocol_configuration {
    mcp { supported_versions = ["2025-11-25", "2026-07-28"] }
  }

  depends_on = [terraform_data.permission_wait]
}

# ---------- Approval page ----------
# AWS hosts it. People sign in with Auth0 and connect Google once, and AgentCore keeps the approval
# for that person whichever app they use next. Claude cannot finish an approval itself.

resource "aws_bedrockagentcore_oauth2_credential_provider" "portal" {
  count                      = var.auth0_portal == null ? 0 : 1
  name                       = "${var.name}-portal"
  credential_provider_vendor = "CustomOauth2"

  oauth2_provider_config {
    custom_oauth2_provider_config {
      client_id                    = var.auth0_portal.client_id
      client_authentication_method = "CLIENT_SECRET_POST"
      client_secret_source         = "EXTERNAL"
      client_secret_config {
        secret_id = var.auth0_portal.secret_arn
        json_key  = "client_secret"
      }
      oauth_discovery { discovery_url = local.discovery_url }
    }
  }
}

data "aws_iam_policy_document" "portal_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["bedrock-agentcore.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["${local.arn}:consent-portal/*"]
    }
  }
}

# From AWS's documented portal role, narrowed to this gateway and these two secrets.
data "aws_iam_policy_document" "portal" {
  count = var.auth0_portal == null ? 0 : 1
  statement {
    actions = [
      "bedrock-agentcore:GetGateway",
      "bedrock-agentcore:GetGatewayTarget",
      "bedrock-agentcore:ListGatewayTargets",
    ]
    resources = [aws_bedrockagentcore_gateway.this.gateway_arn]
  }
  statement {
    actions = [
      "bedrock-agentcore:GetOauth2CredentialProvider",
      "bedrock-agentcore:ListOauth2CredentialProviders",
    ]
    resources = [
      "${local.arn}:token-vault/default",
      "${local.arn}:token-vault/default/oauth2credentialprovider/${var.name}-*",
    ]
  }
  statement {
    actions = [
      "bedrock-agentcore:CompleteResourceTokenAuth",
      "bedrock-agentcore:GetResourceOauth2Token",
      "bedrock-agentcore:GetWorkloadAccessTokenForJWT",
    ]
    resources = ["*"]
  }
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [var.auth0_portal.secret_arn, var.google_client_secret_arn]
  }
}

resource "aws_iam_role" "portal" {
  count              = var.auth0_portal == null ? 0 : 1
  name               = "${var.name}-portal"
  assume_role_policy = data.aws_iam_policy_document.portal_trust.json
}

resource "aws_iam_role_policy" "portal" {
  count  = var.auth0_portal == null ? 0 : 1
  name   = "portal"
  role   = aws_iam_role.portal[0].id
  policy = data.aws_iam_policy_document.portal[0].json
}

resource "awscc_bedrockagentcore_consent_portal" "this" {
  count              = var.auth0_portal == null ? 0 : 1
  name               = var.name
  description        = "Connect your Google Calendar"
  execution_role_arn = aws_iam_role.portal[0].arn
  tags               = [{ key = "Project", value = var.name }]

  idp_config = {
    credential_provider_arn = aws_bedrockagentcore_oauth2_credential_provider.portal[0].credential_provider_arn
    scopes                  = ["openid", "profile"]
    audience                = auth0_resource_server.gateway.identifier
  }

  sources = [{ type = "agentcore-gateway", identifier = aws_bedrockagentcore_gateway.this.gateway_id }]

  depends_on = [aws_iam_role_policy.portal]

  lifecycle {
    precondition {
      condition     = var.claude_connector
      error_message = "auth0_portal needs claude_connector = true."
    }
  }
}

output "google_redirect_uri" {
  value       = aws_bedrockagentcore_oauth2_credential_provider.google.callback_url
  description = "Add this to the Google OAuth client as an authorized redirect URI."
}

output "portal_client_id" {
  value       = one(auth0_client.portal[*].client_id)
  description = "Goes in auth0_portal in terraform.tfvars. Empty unless claude_connector is on."
}

output "claude" {
  description = "For Claude's Add custom connector window. The client secret is in Auth0."
  value = var.claude_connector ? {
    server_url = aws_bedrockagentcore_gateway.this.gateway_url
    client_id  = auth0_client.claude[0].client_id
  } : null
}

output "portal_url" {
  value       = local.portal_url
  description = "Where people connect Google Calendar."
}

output "shared" {
  description = "Values the demo stack reads."
  value = {
    name                = var.name
    region              = var.region
    app_url             = var.app_url
    gateway_id          = aws_bedrockagentcore_gateway.this.gateway_id
    gateway_arn         = aws_bedrockagentcore_gateway.this.gateway_arn
    gateway_url         = aws_bedrockagentcore_gateway.this.gateway_url
    policy_engine_id    = aws_bedrockagentcore_policy_engine.this.policy_engine_id
    portal_url          = local.portal_url
    google_provider_arn = aws_bedrockagentcore_oauth2_credential_provider.google.credential_provider_arn
    claude_provider_arn = aws_bedrockagentcore_api_key_credential_provider.claude.credential_provider_arn
    auth0_domain        = var.auth0_domain
    auth0_client_id     = auth0_client.chatbot.client_id
    auth0_audience      = auth0_resource_server.gateway.identifier
    auth0_connection    = auth0_connection.users.name
  }
}
