output "instance_id" {
  description = "Vultr instance ID."
  value       = vultr_instance.vpn.id
}

output "server_ip" {
  description = "Public IPv4 address of the Vultr VPN server."
  value       = vultr_instance.vpn.main_ip
}

output "server_ipv6" {
  description = "Public IPv6 address of the Vultr VPN server (if assigned)."
  value       = vultr_instance.vpn.v6_main_ip
}

output "region" {
  description = "Vultr region ID where the server is deployed."
  value       = vultr_instance.vpn.region
}

output "plan" {
  description = "Vultr compute plan ID used for the server."
  value       = vultr_instance.vpn.plan
}

output "vpn_port" {
  description = "UDP port WireGuard listens on."
  value       = var.vpn_port
}

output "firewall_group_id" {
  description = "Vultr firewall group ID attached to the server."
  value       = vultr_firewall_group.vpn.id
}
