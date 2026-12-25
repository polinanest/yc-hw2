import json
import subprocess
from pathlib import Path

outputs = json.loads(
    subprocess.check_output(["terraform", "output", "-json"])
)

nat = outputs["nat_public_ip"]["value"]
nginx = outputs["nginx_private_ip"]["value"]
clickhouse = outputs["clickhouse_private_ip"]["value"]
backends = outputs["backend_ips"]["value"]

lines = [
    "[nginx]",
    f"hw2-nginx ansible_host={nginx}",
    "",
    "[clickhouse]",
    f"hw2-clickhouse ansible_host={clickhouse}",
    "",
    "[backends]"
]

for name, ip in backends.items():
    lines.append(f"{name} ansible_host={ip}")

lines.extend([
    "",
    "[all:vars]",
    "ansible_user=ubuntu",
    "ansible_python_interpreter=/usr/bin/python3",
    "ansible_ssh_private_key_file=~/.ssh/id_ed25519",
    f"ansible_ssh_common_args=-o ProxyJump=ubuntu@{nat} -o StrictHostKeyChecking=accept-new"
])

Path("inventory.ini").write_text("\n".join(lines) + "\n")
print("Inventory generated")
