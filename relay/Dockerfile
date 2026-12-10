FROM golang:1.25-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY *.go ./
RUN CGO_ENABLED=0 go build -trimpath -o /out/relay .

FROM alpine:3.22
RUN apk add --no-cache ca-certificates && adduser -D -u 10001 relay
USER relay
COPY --from=build /out/relay /usr/local/bin/relay
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/relay"]
