FROM node:26-alpine AS builder

WORKDIR /app

COPY ./package*.json ./

RUN npm install

COPY . .

ENV MONGODB_URI=""
ENV PORT=8080

CMD [ "node", "./server.js" ]