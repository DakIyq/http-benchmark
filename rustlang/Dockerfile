# Build and test inside the container; the host needs no Rust toolchain.
# Build and runtime images share the same Debian release, so glibc matches.
FROM docker.io/library/rust:1-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY src ./src
ARG RUN_TESTS=true
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/src/target \
    if [ "$RUN_TESTS" = "true" ]; then cargo test --locked; fi && \
    cargo build --release --locked && \
    cp target/release/rustlang /server

FROM docker.io/library/debian:bookworm-slim
COPY --from=build /server /server
USER 65532
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["/server"]
