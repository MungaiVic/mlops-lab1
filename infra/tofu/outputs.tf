locals {
  # Exclude Docker bridge addresses (172.x) so list order cannot matter
  vm_primary_ip = one([
    for ip in multipass_instance.platform.ipv4 : ip
    if !startswith(ip, "172.")
  ])
}

output "vm_ips" {
  value = multipass_instance.platform.ipv4
}

output "vm_primary_ip" {
  value = local.vm_primary_ip
}

output "ansible_inventory" {
  description = "INI inventory for Ansible"
  value       = <<-EOT
      [platform]
      ${var.vm_name} ansible_host=${multipass_instance.platform.ipv4[0]} ansible_user=platform
    EOT
}
