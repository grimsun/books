# Build: docker build -t books-server -f server/Dockerfile server
FROM swift:6.4.3-noble AS build
WORKDIR /src
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY Sources Sources
# The test target must exist for the package to load, even though only the server is built.
COPY Tests Tests
RUN swift build -c release --static-swift-stdlib --product books-server \
 && cp "$(swift build -c release --show-bin-path)/books-server" /books-server

FROM ubuntu:24.04
# Poppler renders PDF covers and reads PDF metadata; libxml2 parses EPUB and FB2.
RUN apt-get update \
 && apt-get install -y --no-install-recommends poppler-utils libxml2 tzdata ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /books-server /usr/local/bin/books-server
ENV BOOKS_DATA=/data BOOKS_PORT=7080
VOLUME /data
EXPOSE 7080
HEALTHCHECK --interval=60s --timeout=5s CMD ["bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/7080 && printf 'GET /healthz HTTP/1.1\\r\\nHost: localhost\\r\\nConnection: close\\r\\n\\r\\n' >&3 && timeout 4 grep -q '\"ok\"' <&3"]
ENTRYPOINT ["books-server"]
