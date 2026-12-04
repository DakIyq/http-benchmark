# Build and test inside the container; the host needs no JDK or Maven.
FROM docker.io/library/maven:3-eclipse-temurin-21 AS build
WORKDIR /src
COPY pom.xml ./
COPY src ./src
ARG RUN_TESTS=true
RUN --mount=type=cache,target=/root/.m2 \
    if [ "$RUN_TESTS" = "true" ]; then SKIP=""; else SKIP="-DskipTests"; fi && \
    mvn -B -q package $SKIP && \
    cp target/springboot-0.1.0.jar /app.jar

FROM docker.io/library/eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /app.jar app.jar
USER 65532
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
