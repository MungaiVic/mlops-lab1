variable "state_passphrase" {
  description = "Passphrase used to derive the OpenTofu state encryption key"
  type        = string
  sensitive   = true
}

terraform {
  required_version = ">= 1.13.0"

  required_providers {
    multipass = {
      source  = "todoroff/multipass"
      version = "~> 2.4"
    }
  }

  encryption {
    key_provider "pbkdf2" "state_key" {
      passphrase = var.state_passphrase
      # Default is 600,000 iterations of SHA-512; minimum is 100,000.
    }

    method "aes_gcm" "state_method" {
      keys = key_provider.pbkdf2.state_key
    }

    # Temporary migration block: remove after the first encrypted apply
    method "unencrypted" "migrate" {}

    state {
      method   = method.aes_gcm.state_method
      enforced = true
    }

    plan {
      method = method.aes_gcm.state_method
      fallback {
        method = method.unencrypted.migrate
      }
      enforced = false
    }
  }


}

provider "multipass" {}
