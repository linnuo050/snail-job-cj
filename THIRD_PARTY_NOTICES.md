# Third-party notices

This project uses Apache License 2.0; see LICENSE.

## Vendored HTTP/2 transport

`vendor/h2c/src` is adapted from `grpc-cj/src/http`, commit
`fc57dcd54216fc260884234911bbc034022a79eb`:
https://gitcode.com/Cangjie-SIG/grpc-cj

That directory is derived from Huawei Cangjie stdx HTTP sources, with Yesokim
modifications. Original per-file copyright, attribution and license notices are
preserved. See `vendor/h2c/LICENSE` (Apache-2.0 with Runtime Library Exception)
and `vendor/h2c/LICENSE-APACHE`.

Our modifications: package isolation as `snailjob_h2c`, dedicated plain HTTP/2
prior-knowledge support, scheme validation, RFC-compliant handling of unknown
SETTINGS, replacement-engine selection on reconnect, and removal of unused
file/multipart handlers with platform-specific path checks. Details are listed in
`vendor/h2c/UPSTREAM.md`. It is a private SDK transport dependency, not a general
purpose replacement for stdx HTTP.

## Protocol and design references

The protobuf schema is from SnailJob Go under Apache-2.0:
https://gitee.com/opensnail/snail-job-go

Protocol behavior was checked against Java SnailJob 2.0.2 and the official
Go/Python clients. Reference revisions:

- Java SnailJob 2.0.2 release baseline: `cacc2b698`; checked source revision:
  `9e04d2d904fbcba2ed63827bd36fd38b3238fcd5`.
- Go: `8e99d4ab7169c0bd0df08d4affd2b80785c4fe6d`.
- Python: `9d6cd046a6bc4d3af9290330c65a15353ca5d785`.

Core SDK code in src is a Cangjie implementation; it does not embed or invoke
those clients.

## External dependencies

Cangjie SDK and stdx are supplied by the developer's build and runtime
environment. The SDK does not embed a compiler or another language runtime.
The reference clients listed above are protocol design references, not package
or runtime dependencies.
