variable "region" {
  description = "Vultr region ID where the VPN server will be created (e.g., ewr, lax, fra, sgp)."
  type        = string
}

variable "plan" {
  description = "Vultr compute plan ID (e.g., vc2-1c-0.5gb or vc2-1c-1gb)."
  type        = string
  default     = "vc2-1c-1gb"
}

variable "label" {
  description = "Label and hostname assigned to the Vultr VPN instance."
  type        = string
  default     = "personal-vpn"
}

variable "vpn_port" {
  description = "UDP port WireGuard listens on."
  type        = number
  default     = 51820

  validation {
    condition     = var.vpn_port >= 1 && var.vpn_port <= 65535
    error_message = "vpn_port must be between 1 and 65535."
  }
}

variable "server_private_key" {
  description = "Ephemeral WireGuard private key for the server (generated locally by setup.ps1)."
  type        = string
  sensitive   = true
}

variable "client_public_key" {
  description = "Ephemeral WireGuard public key for the client (generated locally by setup.ps1)."
  type        = string
}

variable "enable_ssh" {
  description = "Optional: allow SSH (TCP 22) in the Vultr firewall from ssh_allowed_cidr for debugging."
  type        = bool
  default     = false
}

variable "ssh_allowed_cidr" {
  description = "IPv4 CIDR allowed to SSH when enable_ssh = true (e.g., 203.0.113.10/32)."
  type        = string
  default     = "0.0.0.0/0"
}
