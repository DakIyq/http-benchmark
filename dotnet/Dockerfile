# Build and test inside the container; the host needs no .NET SDK.
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src
COPY . .
ARG RUN_TESTS=true
RUN --mount=type=cache,target=/root/.nuget/packages \
    dotnet restore Benchmark.slnx && \
    if [ "$RUN_TESTS" = "true" ]; then dotnet test Benchmark.slnx -c Release --no-restore; fi && \
    dotnet publish Benchmark/Benchmark.csproj -c Release --no-restore -o /out

FROM mcr.microsoft.com/dotnet/aspnet:10.0
WORKDIR /app
COPY --from=build /out .
USER app
# Program.cs binds to $PORT; clear the image default so Kestrel does not warn about overriding it.
ENV PORT=8080 ASPNETCORE_HTTP_PORTS=
EXPOSE 8080
ENTRYPOINT ["dotnet", "Benchmark.dll"]
