FROM python@sha256:d7b6a37ac99f6b70421289ab39653d5afa3442dbf8da38fe9da1faed005561d8

# garmindb 4.0.1 — upstream published fitfile 2.0.0 and idbutils 1.3.0, so the
# dependency tree resolves again. v4.0.1 is a schema-breaking release: the
# first run after upgrading requires garmindb_cli.py --rebuild_db against the
# existing databases before the normal sync cycle works. Renovate
# tracks the pip pin through the pypi datasource (see renovate.json) and
# rewrites the base-image digest pin (see the tag@digest form above).
ENV PIP_DISABLE_PIP_VERSION_CHECK=1

RUN apt-get update && \
    apt-get install -y --no-install-recommends \
      sqlite3 \
      tini && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# garmindb declares fitfile>=2.0.0 and idbutils>=1.3.0 rather than exact pins;
# pin the minimums so the dependency tree stays reproducible across builds.
RUN pip install --no-cache-dir "garmindb==4.0.1" "fitfile==2.0.0" "idbutils==1.3.0"

ENV HOME=/local-databases \
    PYTHONUNBUFFERED=1

RUN groupadd -r -g 1000 garmin && useradd -r -u 1000 -g garmin -d /local-databases -s /sbin/nologin garmin && \
    mkdir -p /local-databases && chown garmin:garmin /local-databases

# garmindb_cli.py opens garmindb.log relative to the current working
# directory, so WORKDIR must be a non-root-owned writable path. WORKDIR also
# keeps the smoke test (--help) working in a bare docker run without mounts.
WORKDIR /local-databases

COPY --chmod=0755 entrypoint.sh /entrypoint.sh
COPY --chmod=0755 fetch_metrics.py /usr/local/bin/fetch_metrics.py

USER garmin

# The -g flag forwards signals to the child's process group, ensuring sleep(1)
# is also terminated on SIGTERM for graceful container shutdown.
ENTRYPOINT ["/usr/bin/tini", "-g", "--"]
CMD ["/entrypoint.sh"]
