packer {
  required_version = ">= 1.9.0"

  required_plugins {
    virtualbox = {
      version = ">= 1.0.7"
      source  = "github.com/hashicorp/virtualbox"
    }
  }
}

variable "iso_url" {
  type = string
}

variable "iso_checksum" {
  type = string
}

variable "box_output" {
  type    = string
  default = "output/winkee-win10eval.box"
}

variable "vm_name" {
  type    = string
  default = "winkee-build-win10eval"
}

variable "cpus" {
  type    = number
  default = 4
}

variable "memory" {
  type    = number
  default = 4096
}

variable "disk_size_mb" {
  type    = number
  default = 81920
}

variable "headless" {
  type    = bool
  default = true
}

source "virtualbox-iso" "win10eval" {
  vm_name       = var.vm_name
  guest_os_type = "Windows10_64"
  headless      = var.headless

  iso_url      = var.iso_url
  iso_checksum = var.iso_checksum
  iso_interface = "sata"

  disk_size            = var.disk_size_mb
  hard_drive_interface = "sata"
  format               = "ova"

  cpus   = var.cpus
  memory = var.memory

  floppy_files = [
    "answer/Autounattend.xml",
    "scripts/bootstrap.ps1",
  ]

  vboxmanage = [
    ["modifyvm", "{{.Name}}", "--firmware", "bios"],
    ["modifyvm", "{{.Name}}", "--paravirtprovider", "default"],
    ["modifyvm", "{{.Name}}", "--graphicscontroller", "vboxsvga"],
    ["modifyvm", "{{.Name}}", "--vram", "64"],
    ["modifyvm", "{{.Name}}", "--audio", "none"],
    ["modifyvm", "{{.Name}}", "--usb", "on"],
    ["modifyvm", "{{.Name}}", "--usbehci", "on"],
    ["modifyvm", "{{.Name}}", "--natdnshostresolver1", "on"],
    ["modifyvm", "{{.Name}}", "--ioapic", "on"],
    ["modifyvm", "{{.Name}}", "--clipboard", "bidirectional"],
  ]

  communicator            = "winrm"
  winrm_username          = "vagrant"
  winrm_password          = "vagrant"
  winrm_timeout           = "4h"
  winrm_use_ssl           = false
  winrm_insecure          = true
  pause_before_connecting = "2m"

  shutdown_command = "shutdown /s /t 10 /f /d p:4:1 /c \"WinKEE base box build\""
  shutdown_timeout = "30m"

  output_directory = "output/${var.vm_name}"
  output_vagrant   = var.box_output
}

build {
  name    = "winkee-win10eval"
  sources = ["source.virtualbox-iso.win10eval"]

  provisioner "powershell" {
    script = "scripts/finalize.ps1"
  }
}
