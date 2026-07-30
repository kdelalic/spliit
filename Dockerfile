FROM node:22-alpine AS base

WORKDIR /usr/app

ARG NEXT_PUBLIC_BASE_URL=http://localhost:3000
ARG NEXT_PUBLIC_ENABLE_EXPENSE_DOCUMENTS=false
ARG NEXT_PUBLIC_ENABLE_RECEIPT_EXTRACT=false
ARG NEXT_PUBLIC_ENABLE_CATEGORY_EXTRACT=false
ARG S3_UPLOAD_BUCKET
ARG S3_UPLOAD_REGION
ARG S3_UPLOAD_ENDPOINT
ARG SPLIIT_ALLOWED_ORIGINS=localhost:3000

ENV NEXT_PUBLIC_BASE_URL=${NEXT_PUBLIC_BASE_URL} \
    NEXT_PUBLIC_ENABLE_EXPENSE_DOCUMENTS=${NEXT_PUBLIC_ENABLE_EXPENSE_DOCUMENTS} \
    NEXT_PUBLIC_ENABLE_RECEIPT_EXTRACT=${NEXT_PUBLIC_ENABLE_RECEIPT_EXTRACT} \
    NEXT_PUBLIC_ENABLE_CATEGORY_EXTRACT=${NEXT_PUBLIC_ENABLE_CATEGORY_EXTRACT} \
    S3_UPLOAD_BUCKET=${S3_UPLOAD_BUCKET} \
    S3_UPLOAD_REGION=${S3_UPLOAD_REGION} \
    S3_UPLOAD_ENDPOINT=${S3_UPLOAD_ENDPOINT} \
    SPLIIT_ALLOWED_ORIGINS=${SPLIIT_ALLOWED_ORIGINS}

COPY ./package.json \
     ./package-lock.json \
     ./next.config.mjs \
     ./tsconfig.json \
     ./reset.d.ts \
     ./tailwind.config.js \
     ./postcss.config.js ./
COPY ./scripts ./scripts
COPY ./prisma ./prisma

RUN apk add --no-cache openssl && \
    npm ci --ignore-scripts && \
    npx prisma generate

COPY ./src ./src
COPY ./messages ./messages

ENV NEXT_TELEMETRY_DISABLED=1

COPY scripts/build.env .env
RUN npm run build

RUN rm -r .next/cache

FROM node:22-alpine AS runtime-deps

WORKDIR /usr/app
COPY --from=base /usr/app/package.json /usr/app/package-lock.json /usr/app/next.config.mjs ./
COPY --from=base /usr/app/prisma ./prisma

RUN npm ci --omit=dev --omit=optional --ignore-scripts && \
    npx prisma generate

FROM node:22-alpine AS runner

EXPOSE 3000/tcp
WORKDIR /usr/app

COPY --from=base /usr/app/package.json /usr/app/package-lock.json /usr/app/next.config.mjs ./
COPY --from=runtime-deps /usr/app/node_modules ./node_modules
COPY ./public ./public
COPY ./scripts ./scripts
COPY --from=base /usr/app/prisma ./prisma
COPY --from=base /usr/app/.next ./.next

ENTRYPOINT ["/bin/sh", "/usr/app/scripts/container-entrypoint.sh"]
