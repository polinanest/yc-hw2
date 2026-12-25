output "nat_public_ip" {
  value = yandex_compute_instance.nat.network_interface[0].nat_ip_address
}

output "nginx_public_ip" {
  value = yandex_compute_instance.vm["hw2-nginx"].network_interface[0].nat_ip_address
}

output "nginx_private_ip" {
  value = yandex_compute_instance.vm["hw2-nginx"].network_interface[0].ip_address
}

output "clickhouse_private_ip" {
  value = yandex_compute_instance.vm["hw2-clickhouse"].network_interface[0].ip_address
}

output "backend_ips" {
  value = {
    for name, vm in yandex_compute_instance.vm :
    name => vm.network_interface[0].ip_address
    if local.machines[name] == "backend"
  }
}
