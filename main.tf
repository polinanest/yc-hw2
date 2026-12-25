terraform {
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "0.269.0"
    }
  }
}

provider "yandex" {
  folder_id = var.folder_id
  zone      = var.zone
}

data "yandex_compute_image" "ubuntu" {
  family    = "ubuntu-2404-lts"
  folder_id = "standard-images"
}

data "yandex_compute_image" "nat" {
  family    = "nat-instance-ubuntu"
  folder_id = "standard-images"
}

locals {
  public_cidr  = "10.20.1.0/24"
  private_cidr = "10.20.2.0/24"
  nat_ip       = "10.20.1.10"
  nginx_ip     = "10.20.1.11"

  machines = merge(
    {
      hw2-nginx      = "nginx"
      hw2-clickhouse = "clickhouse"
    },
    {
      for i in range(var.backend_count) :
      "hw2-backend-${i + 1}" => "backend"
    }
  )

  rules = {
    nat = [
      { protocol = "TCP", start = 22, end = 22, cidrs = [var.admin_cidr] },
      { protocol = "ANY", start = 0, end = 65535, cidrs = [local.private_cidr] }
    ]
    nginx = [
      { protocol = "TCP", start = 22, end = 22, cidrs = ["${local.nat_ip}/32"] },
      { protocol = "TCP", start = 80, end = 80, cidrs = ["0.0.0.0/0"] }
    ]
    backend = [
      { protocol = "TCP", start = 22, end = 22, cidrs = ["${local.nat_ip}/32"] },
      { protocol = "TCP", start = 8000, end = 8000, cidrs = ["${local.nginx_ip}/32"] }
    ]
    clickhouse = [
      { protocol = "TCP", start = 22, end = 22, cidrs = ["${local.nat_ip}/32"] },
      { protocol = "TCP", start = 8123, end = 8123, cidrs = [local.private_cidr] }
    ]
  }
}

resource "yandex_vpc_network" "network" {
  name = "hw2-network"
}

resource "yandex_vpc_subnet" "public" {
  name           = "hw2-public"
  zone           = var.zone
  network_id     = yandex_vpc_network.network.id
  v4_cidr_blocks = [local.public_cidr]
}

resource "yandex_vpc_security_group" "sg" {
  for_each   = local.rules
  name       = "hw2-${each.key}-sg"
  network_id = yandex_vpc_network.network.id

  dynamic "ingress" {
    for_each = each.value

    content {
      protocol       = ingress.value.protocol
      port           = ingress.value.start == ingress.value.end ? ingress.value.start : null
      from_port      = ingress.value.start != ingress.value.end ? ingress.value.start : null
      to_port        = ingress.value.start != ingress.value.end ? ingress.value.end : null
      v4_cidr_blocks = ingress.value.cidrs
    }
  }

  egress {
    protocol       = "ANY"
    from_port      = 0
    to_port        = 65535
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_compute_instance" "nat" {
  name        = "hw2-nat"
  hostname    = "hw2-nat"
  platform_id = "standard-v3"
  zone        = var.zone

  resources {
    cores         = 2
    memory        = 2
    core_fraction = 20
  }

  scheduling_policy {
    preemptible = true
  }

  boot_disk {
    auto_delete = true

    initialize_params {
      image_id = data.yandex_compute_image.nat.id
      type     = "network-hdd"
      size     = 15
    }
  }

  network_interface {
    subnet_id          = yandex_vpc_subnet.public.id
    ip_address         = local.nat_ip
    nat                = true
    security_group_ids = [yandex_vpc_security_group.sg["nat"].id]
  }

  metadata = {
    ssh-keys = "ubuntu:${trimspace(file(pathexpand(var.ssh_public_key_path)))}"
  }
}

resource "yandex_vpc_route_table" "routes" {
  name       = "hw2-routes"
  network_id = yandex_vpc_network.network.id

  static_route {
    destination_prefix = "0.0.0.0/0"
    next_hop_address   = yandex_compute_instance.nat.network_interface[0].ip_address
  }
}

resource "yandex_vpc_subnet" "private" {
  name           = "hw2-private"
  zone           = var.zone
  network_id     = yandex_vpc_network.network.id
  v4_cidr_blocks = [local.private_cidr]
  route_table_id = yandex_vpc_route_table.routes.id
}

resource "yandex_compute_instance" "vm" {
  for_each    = local.machines
  name        = each.key
  hostname    = each.key
  platform_id = "standard-v3"
  zone        = var.zone

  resources {
    cores         = 2
    memory        = 2
    core_fraction = 20
  }

  scheduling_policy {
    preemptible = true
  }

  boot_disk {
    auto_delete = true

    initialize_params {
      image_id = data.yandex_compute_image.ubuntu.id
      type     = "network-hdd"
      size     = 15
    }
  }

  network_interface {
    subnet_id  = each.value == "nginx" ? yandex_vpc_subnet.public.id : yandex_vpc_subnet.private.id
    ip_address = each.value == "nginx" ? local.nginx_ip : null
    nat        = each.value == "nginx"

    security_group_ids = [
      yandex_vpc_security_group.sg[each.value].id
    ]
  }

  metadata = {
    ssh-keys = "ubuntu:${trimspace(file(pathexpand(var.ssh_public_key_path)))}"
  }
}
