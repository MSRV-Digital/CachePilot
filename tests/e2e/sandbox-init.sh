#!/usr/bin/env bash
# Boots the sandbox: Docker daemon, fake server layout, API, nginx and cron.
set -euo pipefail

SRC=/opt/cachepilot
# Left over when a kept sandbox starts again
rm -f /srv/ready /var/run/docker.pid /var/run/docker/containerd/containerd.pid
ip addr add 10.99.0.1/32 dev lo
ip addr add 10.99.0.2/32 dev lo

# Docker in Docker on cgroup v2: leave the root group so it can hand out controllers.
if [[ -f /sys/fs/cgroup/cgroup.controllers ]]; then
    mkdir -p /sys/fs/cgroup/init
    xargs -rn1 < /sys/fs/cgroup/cgroup.procs > /sys/fs/cgroup/init/cgroup.procs || true
    sed -e 's/ / +/g' -e 's/^/+/' < /sys/fs/cgroup/cgroup.controllers \
        > /sys/fs/cgroup/cgroup.subtree_control
fi

dockerd --storage-driver=vfs >/var/log/dockerd.log 2>&1 &
for _ in $(seq 1 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
docker load -q -i /srv/images.tar >/dev/null
docker network inspect cachepilot-net >/dev/null 2>&1 || docker network create cachepilot-net >/dev/null

mkdir -p /etc/cachepilot /var/cachepilot/tenants /var/cachepilot/ca \
         /var/cachepilot/backups /var/log/cachepilot
cp "$SRC"/config/*.yaml /etc/cachepilot/
sed -i 's/rate_limit_requests: .*/rate_limit_requests: 100000/' /etc/cachepilot/api.yaml
sed -i -e 's/internal_ip: .*/internal_ip: 10.99.0.1/' \
       -e 's/public_ip: .*/public_ip: 10.99.0.2/' /etc/cachepilot/system.yaml
ln -sf "$SRC/cli/cachepilot" /usr/local/bin/cachepilot

python3 - <<'PY'
import hashlib, json, os, time
key = os.environ["E2E_API_KEY"]
data = {hashlib.sha256(key.encode()).hexdigest(): {
    "name": "e2e", "permissions": ["*"], "created": time.time(),
    "last_used": None, "request_count": 0}}
with open("/etc/cachepilot/api-keys.json", "w") as f:
    json.dump(data, f)
os.chmod("/etc/cachepilot/api-keys.json", 0o600)
PY

cp /srv/nginx-site.conf /etc/nginx/sites-enabled/cachepilot
sed 's/__INTERNAL_IP__/10.99.0.1/' "$SRC/install/nginx/cachepilot-internal.conf" \
    > /etc/nginx/sites-enabled/cachepilot-internal
nginx
cron

# Start the API exactly as the shipped systemd unit does.
exec_line=$(sed -n 's/^ExecStart=//p' "$SRC/install/systemd/cachepilot-api.service")
exec_line=${exec_line//\/opt\/cachepilot\/venv/\/srv\/venv}
cd "$SRC"
export PYTHONDONTWRITEBYTECODE=1
export PATH=/srv/venv/bin:$PATH
export TENANTS_DIR=/var/cachepilot/tenants CA_DIR=/var/cachepilot/ca
export BACKUPS_DIR=/var/cachepilot/backups LOGS_DIR=/var/log/cachepilot
nohup $exec_line >/var/log/api.log 2>&1 </dev/null &
for _ in $(seq 1 30); do
    curl -fs http://127.0.0.1:8000/api/v1/health >/dev/null && break
    sleep 1
done
touch /srv/ready
sleep infinity
