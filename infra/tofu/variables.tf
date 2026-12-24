variable "vm_name" {
  type    = string
  default = "platform-lab-01"
}

variable "image" {
  type    = string
  default = "24.04"
}

variable "cpus" {
  type    = number
  default = 2
}

variable "memory" {
  type    = string
  default = "4G"
}

variable "disk" {
  type    = string
  default = "25G"
}

variable "ssh_public_key_path" {
  type        = string
  description = "Path to the PUBLIC key injected for the platform user"
  default     = "~/.ssh/platform_lab.pub"
}
