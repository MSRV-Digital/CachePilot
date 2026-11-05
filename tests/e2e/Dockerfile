# Sandbox for end-to-end tests: its own Docker daemon, nginx and cron, so
# destructive tests can never reach tenants on the host.
FROM debian:12-slim
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      docker.io docker-compose iptables iproute2 nginx cron openssl jq zip unzip \
      curl procps python3 python3-venv redis-tools ca-certificates gawk \
 && update-alternatives --set iptables /usr/sbin/iptables-legacy \
 && rm -f /etc/nginx/sites-enabled/default \
 && sed -i '/pam_loginuid/s/^/#/' /etc/pam.d/cron
COPY requirements.txt requirements-e2e.txt /tmp/
RUN python3 -m venv /srv/venv \
 && /srv/venv/bin/pip install -q -r /tmp/requirements.txt -r /tmp/requirements-e2e.txt \
 && /srv/venv/bin/playwright install --with-deps chromium
COPY sandbox-init.sh nginx-site.conf /srv/
