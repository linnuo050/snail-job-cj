# HTTP/2 transport provenance

## Source and license

- Repository: https://gitcode.com/Cangjie-SIG/grpc-cj
- Revision: `fc57dcd54216fc260884234911bbc034022a79eb`
- Source directory: `src/http`
- Local package: `snailjob_h2c`

Original source copyright, attribution and modification notices are preserved.
The source is licensed under Apache-2.0 with the applicable Runtime Library
Exception; see `LICENSE` and `LICENSE-APACHE` in this directory. Local changes
are covered by Apache-2.0, subject to the applicable exception.

## Local adaptations

- Change the package declaration from `grpc.http` to `snailjob_h2c`.
- Enable the dedicated HTTP/2 client engine and prior-knowledge h2c server.
- Accept `http` URLs over plain sockets, use port 80 by default, and select the
  replacement engine when reconnecting.
- Validate the `http` scheme in client and server stream handling.
- Ignore unknown SETTINGS identifiers as required by RFC 9113 section 6.5.2.
- Bound the connection handshake, clear its read deadline after negotiation,
  and release queued requests on handshake failure.
- Treat EOF as terminal, make shutdown idempotent, and omit per-request PING.
- Remove unused file upload/download and multipart handlers, including their
  operating-system-specific upload-path checks, unused MIME map and boundary
  validator; SnailJob uses function handlers.

## Supported use

This package is an internal dependency of the SnailJob Cangjie SDK. The SDK
uses unary gRPC over h2c, declares the `grpc-status` trailer, bounds message
sizes and disables outgoing proxy discovery. TLS and generic proxy use are
outside the supported SDK configuration.

Control and data RPCs use separate persistent connections. Calls on each
connection are serialized; general-purpose concurrent-stream support is not
part of the SDK contract.

The `WebSocketConn` raw-stream interface is required by the upstream HTTP/2
body provider. WebSocket implementation and native SHA1 glue are not included.

Build requirements: Cangjie 1.0.5 and stdx 1.0.5.1.
