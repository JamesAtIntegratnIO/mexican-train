terraform {
  # 1.11 for ephemeral resources.
  required_version = ">= 1.11"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 5.0"
    }
    onepassword = {
      source  = "1password/onepassword"
      version = "~> 3.5.0"
    }
  }

  # State lives in Terrakube, in the homelab cluster: organization `integratn`,
  # workspace `mexican-train`. It moved there from the R2 bucket
  # mexican-train-tfstate on 2026-12-28, which is kept as a backup. Terrakube's
  # own runs ignore this block (the executor writes an override with its HTTP
  # state backend); it is here so a plan on a laptop uses the same state.
  cloud {
    hostname     = "terrakube-api.cluster.integratn.tech"
    organization = "integratn"

    workspaces {
      name = "mexican-train"
    }
  }
}

# The API token is read from 1Password, vault `homelab`, item
# `inra-repo-cloudflare-api-token`, section `tofu`, field `api_token`: the
# `infra-repo` account token the integratn infrastructure roots use, which holds
# Workers and DNS write on the account. The provider only returns custom fields
# that are in a section. Ephemeral, so the
# token is used for the run and never written to the state.
data "onepassword_vault" "homelab" {
  name = "homelab"
}

ephemeral "onepassword_item" "cloudflare_api" {
  vault = data.onepassword_vault.homelab.uuid
  title = "inra-repo-cloudflare-api-token"
}

provider "cloudflare" {
  api_token = ephemeral.onepassword_item.cloudflare_api.section_map["tofu"].field_map["api_token"].value
}

# No settings, on purpose. In Terrakube the executor carries OP_CONNECT_HOST and
# a read-only OP_CONNECT_TOKEN, so the provider reads 1Password through Connect.
# On a laptop, OP_ACCOUNT picks the account and the 1Password app approves.
provider "onepassword" {}
