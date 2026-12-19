# The nightly copy of attached files (docs/operations.md, "A copy of the files").
FROM rclone/rclone:1.76.1
RUN apk add --no-cache curl
COPY copy /usr/local/bin/copy
ENTRYPOINT ["/usr/local/bin/copy"]
