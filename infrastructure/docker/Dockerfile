FROM node:24-bookworm-slim@sha256:b8ef318092bacd1c39b6c63bd42e4b517f26858d5103f88c9f91bd05a5c7745a
WORKDIR /app
RUN npm install -g pnpm@10.33.2
COPY . .
RUN pnpm install --frozen-lockfile && pnpm build
USER node
CMD ["node","apps/api/dist/main.js"]
