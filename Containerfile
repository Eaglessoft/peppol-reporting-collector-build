FROM eclipse-temurin:21-jre
LABEL org.opencontainers.image.source="https://github.com/eaglessoft/peppol-reporting-collector-build"
WORKDIR /app
COPY --chmod=0444 collector.jar /app/collector.jar
EXPOSE 8080
ENTRYPOINT ["java", "-XX:-UseBASE64Intrinsics", "-jar", "/app/collector.jar"]
