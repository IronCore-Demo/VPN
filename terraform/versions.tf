terraform {
  required_version = ">= 1.5.0"

  required_providers {
    vultr = {
      source  = "vultr/vultr"
      version = "~> 2.34.0"
    }
  }
}

provider "vultr" {
  # Automatically reads the VULTR_API_KEY environment variable.
}
