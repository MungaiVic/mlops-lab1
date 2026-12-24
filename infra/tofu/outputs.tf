output "vm_ips" {
  value = multipass_instance.platform.ipv4
}

output "ansible_inventory" {
  description = "INI inventory for Ansible"
  value       = <<-EOT
      [platform]
      ${var.vm_name} ansible_host=${multipass_instance.platform.ipv4[0]} ansible_user=platform
    EOT
}
