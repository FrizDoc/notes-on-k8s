FROM node:26-alpine AS builder
WORKDIR /app

COPY ./package*.json ./
RUN npm ci

COPY . .
RUN npm run build

# --- Runner Stage ---
FROM node:26-alpine AS runner
WORKDIR /app/build

ENV NODE_ENV=production
ENV PORT=3000
ENV HOSTNAME="0.0.0.0"

# Set ownership on the WORKDIR and pre-create the Next.js image cache directory
RUN mkdir -p .next/cache && chown -R node:node /app/build

# Switch to the built-in non-root user
USER node

# Copy standalone build output with node:node ownership
COPY --from=builder --chown=node:node /app/.next/standalone ./
COPY --from=builder --chown=node:node /app/public ./public
COPY --from=builder --chown=node:node /app/.next/static ./.next/static

EXPOSE 3000

CMD ["node", "./server.js"]
