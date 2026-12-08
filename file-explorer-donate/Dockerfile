FROM oven/bun:1-alpine

WORKDIR /app

COPY package.json tsconfig.json dev-keys.json ./
COPY src ./src

RUN mkdir -p /app/data && chown -R bun:bun /app

USER bun

ENV HOST=0.0.0.0
ENV PORT=8787
ENV DATA_FILE=/app/data/donate-store.json

EXPOSE 8787

HEALTHCHECK --interval=30s --timeout=5s --start-period=5s --retries=3 \
  CMD bun -e 'fetch("http://127.0.0.1:" + (process.env.PORT || 8787) + "/health").then((r) => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))'

CMD ["bun", "run", "src/index.ts"]
