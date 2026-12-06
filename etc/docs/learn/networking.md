<!-- nytrix-doc: {"audience":"user","featured":false,"group":"learn","order":420,"summary":"Choose an HTTP, socket, server, or tube API and handle host-specific failures."} -->
# Networking

Choose the highest-level API that still exposes the data your program needs.
The standard library provides HTTP requests, local servers, process/network
tubes, and raw sockets. Browser networking uses a separate host contract.

Prerequisites: a compiler and a target that provides the network API in use.

## Choose a layer

| Need | Starting point | Notes |
| --- | --- | --- |
| HTTP client | `core.os.net` | Use request options and inspect status, headers, body, and error. |
| Local HTTP server | `core.os.net.server` | Useful for local tools and deterministic tests. |
| Interactive process or service | `core.os.net` tube APIs | Use timeouts and retain the transcript when diagnosing a failure. |
| Direct TCP protocol | `core.os.net.socket` | The caller owns connection, framing, timeout, and close behavior. |
| Browser fetch or WebSocket | Browser host APIs | Permissions, origin policy, and server availability apply. See [Browser](browser.md). |

## Native HTTP/2 client

Select the Ny HTTP/2 transport for an HTTPS request that returns a parsed response:

```ny
use core.os.net (requests_request)

def response = requests_request("GET", "https://example.com/", 0, 0, {"transport": "h2", "timeout_sec": 10})
if response["ok"] { print(response["status"], response["body"]) }
```

The explicit `transport: "h2"` route uses the native TLS 1.3 client with ALPN
`h2`, certificate verification, HPACK, bounded frames, and stream flow control.
Server-certificate validation checks the hostname, chain, validity period,
`serverAuth` EKU when EKU is present, and `digitalSignature` when leaf KeyUsage
is present.
It requires an HTTPS URL and returns `transport: "native-h2"` and
`protocol: "HTTP/2"` on success. A rejected or failed request has `ok: false`
and an `error_code` when the transport reports one. Raw HTTP/1.x response
methods cannot represent the binary HTTP/2 exchange; use the parsed request
API. The native route currently performs one request per connection. For
redirect handling, proxies, other TLS versions, and the full libcurl option
set, keep the default curl-backed route.

On Linux, TLS 1.3 AES-GCM records of at least 128 bytes use authenticated
OpenSSL EVP operations through the system `libcrypto` for throughput. This
is a runtime/link requirement of the accelerated Linux path, independent of
Z3 and Unicorn. Other targets, unusual nonce lengths, and small records use
the portable Ny AES-GCM implementation; set `NY_GCM_DISABLE_ACCEL=1` to
exercise that fallback on Linux. Decryption authenticates the complete GCM
tag before returning plaintext. The native H2 route does not disable
certificate or hostname verification when trust checks fail.

Find current function names and signatures in the checked-out library:

```bash
ny doc search --symbols request
ny doc search --symbols socket_connect
ny doc get core.os.net
```

## Failure handling

Network operations can fail because a name does not resolve, a connection is
refused, a remote peer closes early, a timeout expires, or a browser denies a
capability. Check the API's returned status or error value; do not treat a
nonempty response as proof of success.

Set an explicit timeout for external services. Prefer a local server or fake
peer in tests, and make the test assert the response status and body. Record the
request metadata or tube transcript when reproducing failures.

## Protocol coverage

Controlled loopback tests cover DICT multiline replies, tagged IMAP replies,
FTP commands, TFTP uploads and downloads with a server-selected transfer port,
SSH negotiation and authentication, and SFTP multi-chunk transfers. Local
HTTP/2 tests cover TLS, ALPN, connection errors, and large request and response
bodies.

QUIC packet protection and QPACK have local regression fixtures. Live external
HTTP/3 interoperability remains unverified. Examples and protocol-specific
limits live with the relevant modules under `core.os.net`.

## Portability

Native sockets and process APIs are not automatically available in a browser
build. Browser `fetch` and WebSocket operations also depend on browser policy
and user permissions. Use [Execution routes](status.md#execution-routes) and
[Implementation status](status.md) to check the target you intend to ship.

Next:

- [Tooling](tooling.md#find-api-documentation) — find current networking signatures.
- [Browser](browser.md) — check browser host and permissions.
- [Testing](testing.md) — exercise error and timeout paths.
- Network transport boundaries and parser invariants are documented beside the
  relevant modules in `core/os/net/`; see [Testing](testing.md) for verification guidance.
