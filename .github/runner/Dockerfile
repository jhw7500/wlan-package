# GitHub's runner image (Ubuntu 24.04) with every package that the workflows install, because the
# container refuses sudo. scripts/qa/test_ci_runner.py compares the two lists.
FROM ghcr.io/actions/actions-runner@sha256:c42d2486c3e48af611257202bf1616cceaa916d5b56d5a1c84a5a138d206e84f
USER root
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    bc build-essential busybox dpkg-dev fakeroot gawk iptables jq libpcap-dev logrotate openssh-server \
    python3-cryptography python3-pip rsyslog shellcheck tshark wpasupplicant \
 && rm -rf /var/lib/apt/lists/*
RUN python3 -m pip install --break-system-packages --no-cache-dir pytest jsonschema
COPY --chmod=755 require-private.sh /opt/wlan-package-ci/require-private.sh
ENV LANG=C.UTF-8
USER runner
