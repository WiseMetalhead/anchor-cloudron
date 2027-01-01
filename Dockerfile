FROM cloudron/base:6.0.3@sha256:ea744c8ea9444a4a04a5e73de8e9dff6e40c69f6c7d1992147e7674710d00979 AS node-base

ARG NODE_VERSION=26.15.1
ARG NODE_SHA256=382e7f8a496c242fcfa2063d23d7904cb5b0629a6cb059e26548f047511e41ae

RUN curl -fsSLO "https://nodejs.org/download/release/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" && \
    echo "${NODE_SHA256}  node-v${NODE_VERSION}-linux-x64.tar.xz" | sha256sum --check --strict && \
    mkdir -p /usr/local/node && \
    tar -xJf "node-v${NODE_VERSION}-linux-x64.tar.xz" --strip-components=1 -C /usr/local/node && \
    rm "node-v${NODE_VERSION}-linux-x64.tar.xz"

ENV PATH=/usr/local/node/bin:$PATH

FROM node-base AS build

ARG PNPM_VERSION=12.23.0
RUN apt-get update && \
    apt-get install -y --no-install-recommends patch && \
    rm -rf /var/cache/apt /var/lib/apt/lists && \
    npm install --global "pnpm@${PNPM_VERSION}"

COPY patches/0001-oidc-public-mobile-client.patch /tmp/0001-oidc-public-mobile-client.patch

# renovate: datasource=github-releases depName=zhfahim/anchor versioning=semver extractVersion=^v(?<version>.+)$
ARG ANCHOR_VERSION=0.19.0

RUN mkdir -p /app/build && \
    curl -fsSL "https://github.com/ZhFahim/anchor/archive/refs/tags/v${ANCHOR_VERSION}.tar.gz" \
      | tar -xz -C /app/build --strip-components=1 -f - && \
    cd /app/build && \
    patch --batch --forward --strip=1 < /tmp/0001-oidc-public-mobile-client.patch

WORKDIR /app/build/server
RUN pnpm install --frozen-lockfile && \
    pnpm prisma generate && \
    pnpm test src/auth/oidc/oidc-client.service.spec.ts && \
    pnpm build && \
    if [ -d src/generated ]; then mkdir -p dist/src && cp -R src/generated dist/src/; fi && \
    pnpm prune --prod

WORKDIR /app/build/web
ENV NEXT_TELEMETRY_DISABLED=1
ENV SERVER_URL=http://127.0.0.1:3001
RUN pnpm install --frozen-lockfile && pnpm build

FROM node-base AS final

ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV PATH=/usr/local/node/bin:$PATH

RUN mkdir -p /app/code/server /app/code/web /app/pkg && \
    sed -e 's,^logfile=.*$,logfile=/run/supervisord.log,' \
        -e 's,^pidfile=.*$,pidfile=/run/supervisord.pid,' \
        -i /etc/supervisor/supervisord.conf

COPY --from=build /app/build/server/dist /app/code/server/dist
COPY --from=build /app/build/server/node_modules /app/code/server/node_modules
COPY --from=build /app/build/server/prisma /app/code/server/prisma
COPY --from=build /app/build/server/package.json /app/code/server/package.json
COPY --from=build /app/build/server/prisma.config.ts /app/code/server/prisma.config.ts

COPY --from=build /app/build/web/.next/standalone /app/code/web
COPY --from=build /app/build/web/.next/static /app/code/web/.next/static
COPY --from=build /app/build/web/public /app/code/web/public

COPY supervisor/anchor.conf /etc/supervisor/conf.d/anchor.conf
COPY start.sh /app/pkg/start.sh
COPY LICENSE /app/pkg/LICENSE

WORKDIR /app/code
EXPOSE 3000
CMD [ "/app/pkg/start.sh" ]
