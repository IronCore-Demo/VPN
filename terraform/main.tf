data "vultr_os" "ubuntu" {
  filter {
    name   = "name"
    values = ["Ubuntu 24.04 LTS x64"]
  }
}

resource "vultr_firewall_group" "vpn" {
  description = "${var.label}-fw-${var.region}"
}

resource "vultr_firewall_rule" "wireguard_ipv4" {
  firewall_group_id = vultr_firewall_group.vpn.id
  protocol          = "udp"
  ip_type           = "v4"
  subnet            = "0.0.0.0"
  subnet_size       = 0
  port              = tostring(var.vpn_port)
  notes             = "WireGuard VPN UDP (IPv4)"
}

resource "vultr_firewall_rule" "wireguard_ipv6" {
  firewall_group_id = vultr_firewall_group.vpn.id
  protocol          = "udp"
  ip_type           = "v6"
  subnet            = "::"
  subnet_size       = 0
  port              = tostring(var.vpn_port)
  notes             = "WireGuard VPN UDP (IPv6)"
}

resource "vultr_firewall_rule" "ssh_ipv4" {
  count             = var.enable_ssh ? 1 : 0
  firewall_group_id = vultr_firewall_group.vpn.id
  protocol          = "tcp"
  ip_type           = "v4"
  subnet            = split("/", var.ssh_allowed_cidr)[0]
  subnet_size       = tonumber(split("/", var.ssh_allowed_cidr)[1])
  port              = "22"
  notes             = "Optional SSH access"
}

resource "vultr_startup_script" "vpn_bootstrap" {
  name = "${var.label}-wg-${var.region}"
  type = "boot"
  script = base64encode(
    replace(
      templatefile("${path.module}/bootstrap.sh.tftpl", {
        server_private_key = var.server_private_key
        client_public_key  = var.client_public_key
        vpn_port           = var.vpn_port
      }),
      "\r\n",
      "\n"
    )
  )
}

resource "vultr_instance" "vpn" {
  label             = "${var.label}-${var.region}"
  hostname          = "${var.label}-${var.region}"
  region            = var.region
  plan              = var.plan
  os_id             = data.vultr_os.ubuntu.id
  firewall_group_id = vultr_firewall_group.vpn.id
  script_id         = vultr_startup_script.vpn_bootstrap.id

  # Enable IPv6 (free on Vultr) so IPv6 traffic routes via VPN instead of leaking
  enable_ipv6 = true

  # Keep costs minimal: disable paid add-ons
  backups          = "disabled"
  ddos_protection  = false
  activation_email = false
}
