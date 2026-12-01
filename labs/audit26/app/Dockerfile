# ------------------------------------------------------------------------------
# OraDBA - Oracle Database Infrastructure and Security, 5630 Muri, Switzerland
# ------------------------------------------------------------------------------
# Name.......: Dockerfile
# Author.....: Stefan Oehrli (oes) stefan.oehrli@oradba.ch
# Editor.....: Stefan Oehrli
# Date.......: 2026.03.28
# Revision...: v0.3.0 (moved to oradba-labs labs/audit26/app, 2026-12-01)
# Purpose....: Python App Container for Oracle Unified Audit Lab Simulation
# Notes......: Uses python-oracledb in Thin Mode - no Oracle Instant Client
#              required. Alpine base for minimal image size.
#              Configuration via environment variables:
#                DB_HOST, DB_PORT, DB_SERVICE
#                APP_USER, APP_PASSWORD
#                SIMULATE_INTERVAL
# Reference..: https://python-oracledb.readthedocs.io
# License....: Apache License Version 2.0, January 2004 as shown
#              at http://www.apache.org/licenses/
# ------------------------------------------------------------------------------

FROM python:3.12-alpine

WORKDIR /app

# Install Python dependencies (gcc/musl-dev needed for oracledb C extension)
# su-exec: minimal privilege-drop tool used by entrypoint.sh before exec'ing simulate.py
COPY requirements.txt .
RUN apk add --no-cache su-exec && \
    apk add --no-cache --virtual .build-deps gcc musl-dev && \
    pip install --no-cache-dir -r requirements.txt && \
    apk del .build-deps && \
    adduser -D -u 1000 appuser

# Copy simulation script and entrypoint (the off-path demo stays with the consumer, ora-db-audit-eng)
COPY simulate.py .
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

# Unbuffered output for real-time Docker log visibility
ENV PYTHONUNBUFFERED=1

ENTRYPOINT ["/entrypoint.sh"]
CMD ["python", "simulate.py"]

# EOF -------------------------------------------------------------------------
