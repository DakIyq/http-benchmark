# Build and test inside the container; the host needs no Go toolchain.
FROM docker.io/library/golang:1.26-bookworm AS build
WORKDIR /src
COPY go.mod go.sum ./
COPY *.go ./
ARG RUN_TESTS=true
RUN --mount=type=cache,target=/go/pkg/mod \
    --mount=type=cache,target=/root/.cache/go-build \
    if [ "$RUN_TESTS" = "true" ]; then go test ./...; fi && \
    CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/server .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/server /server
ENV PORT=8080 GIN_MODE=release
EXPOSE 8080
ENTRYPOINT ["/server"]
