resource "multipass_instance" "platform" {
  name   = var.vm_name
  image  = var.image
  cpus   = var.cpus
  memory = var.memory
  disk   = var.disk

  cloud_init = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    ssh_public_key = trimspace(file(pathexpand(var.ssh_public_key_path)))
  })

  wait_for_cloud_init = true

  timeouts {
    create = "20m"
  }
}
