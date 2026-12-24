terraform {
  required_version = ">= 1.13.0"

  required_providers {
    multipass = {
      source  = "todoroff/multipass"
      version = "~> 2.4"
    }
  }
}

provider "multipass" {

}
