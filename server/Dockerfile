FROM node:26-alpine AS builder

WORKDIR /app

COPY ./package*.json ./

RUN npm ci --omit=dev

COPY . .

ENV MONGODB_URI=""

USER node

ENV PORT=8080

CMD [ "node", "./server.js" ]