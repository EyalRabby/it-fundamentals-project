FROM ubuntu:noble

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    jq \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app

ENV TZ=Asia/Jerusalem

COPY bin/ /app/bin/
COPY data/ /app/data/
COPY raw/ /app/raw/
COPY tools/ /app/tools/
COPY SOURCE.md /app/SOURCE.md

RUN chmod +x /app/bin/*.sh

CMD ["/bin/bash", "-c", "/app/bin/collect.sh && /app/bin/normalise.sh && /app/bin/analyse.sh"]
