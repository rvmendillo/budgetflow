# Stage 1: build the Swift forecasting engine (BudgetFlowCore → bfengine).
FROM swift:6.0-jammy AS engine
WORKDIR /build
COPY Core ./Core
RUN swift build --package-path Core -c release --product bfengine --static-swift-stdlib \
 && cp "$(swift build --package-path Core -c release --show-bin-path)/bfengine" /bfengine

# Stage 2: Node runtime (node:sqlite needs Node ≥ 22.5).
FROM node:22-bookworm-slim
WORKDIR /app
COPY server/package.json ./
COPY server/src ./src
COPY server/scripts ./scripts
COPY --from=engine /bfengine /usr/local/bin/bfengine
ENV NODE_ENV=production DATA_DIR=/data PORT=8787 BFENGINE_PATH=/usr/local/bin/bfengine
RUN mkdir -p /data && chown node:node /data
USER node
VOLUME ["/data"]
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s CMD node -e "fetch('http://127.0.0.1:'+(process.env.PORT||8787)+'/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["node", "src/index.js"]
