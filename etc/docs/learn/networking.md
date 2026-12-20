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
SMTP mail submission, IMAP mailbox commands, POP3 mailbox operations, and FTP
control/data transfers require an established TLS session by default. Before
upgrading, their command clients permit only the protocol's TLS-upgrade
command, limited capability discovery, and session close. A caller that
intentionally accepts plaintext can set allow_plaintext=true on the returned
session.

QUIC packet protection and QPACK have local regression fixtures. Loopback
HTTP/3 exchanges with quic-go v0.48.2 and aioquic v1.3.0 verified the handshake,
HTTP 200 response, and response body. The aioquic run also required a QUIC
Retry. The manual probe in `etc/labs/interop/quic-client.ny` takes the peer's
UDP port, PEM trust bundle or `-` for the system store, hostname, request path,
and expected response body. Append `retry` to require a validated Retry. The
peer must listen on `127.0.0.1` and return a small response without requiring a
dynamic QPACK table.

## Security verification boundaries

The focused offline network probe set covers RFC known-answer vectors, the
pinned Wycheproof AES-GCM, ChaCha20-Poly1305, ECDSA P-256/P-384, Ed25519,
X25519, RSA-PKCS#1 v1.5, and RSA-PSS suites, parser mutation smoke tests, and
local TLS/HTTP/2 integration. The Go `crypto/x509` differential runs the same
126 supported x509-limbo server cases through both verifiers, plus generated
leaf/intermediate/root chains and hostname, time, and trust-store variations.
It prints each disagreement and fails on any case without an explicit policy
classification. Current differences cover Go's stricter self-issued pathLen
handling and known self-issued NameConstraints TODO, Go's more permissive
criticality, AKI/SKI, serial, SAN, EKU, and root/key-usage behavior, its
quadratic NameConstraints guard, and Ny's stricter WebPKI weak-key policy.

The pinned x509-limbo asset contains 208 server cases. The native path probe
executes 126 RFC/weak-key cases using the presented intermediate set; 125
agree with the corpus. One case expects a no-op for an unsupported critical
`otherName` NameConstraints subtree, which Ny rejects fail-closed. The other
82 cases exercise chain or depth limits, CRL processing, EKU/KeyUsage and
NameConstraints policy, or the separate WebPKI profile. The Go differential
uses the same support boundary, so it does not claim coverage for those cases.
`h2spec` exercises an HTTP/2 server. The current native HTTP/2 module is a
client, which is covered by loopback and frame validation fixtures. A Nytrix
HTTP/2 server and the broader QUIC interop runner matrix remain outstanding.

On Linux with OpenSSL 3+, Nytrix has native TLS 1.3 client and server
handshakes over connected TCP sockets. The server verifies that the unencrypted
PEM private key matches the leaf certificate before sending its
CertificateVerify. Ed25519 signing uses Ny's fixed-limb implementation;
ECDSA P-256/P-384/P-521 and RSA-PSS signing still use OpenSSL EVP.
The server negotiates X25519 and AES-128-GCM, AES-256-GCM, or
ChaCha20-Poly1305, then exposes `tls13_read_application`,
`tls13_write_application`, and `tls13_close` for the established session.
AES-GCM uses the system EVP implementation for supported Linux records; the
portable fallback uses the constant-time bitsliced AES path, including short
records and platforms without EVP.
ChaCha20-Poly1305 uses the constant-time tag check and wipes its per-record
one-time key and working ChaCha state after use.
TLS X25519 public keys and shared secrets use OpenSSL's provider-backed EVP
implementation on Linux; temporary raw key buffers are wiped after each call.
TLS handshakes return `NET_EUNSUP` on other platforms until a constant-time
X25519 provider is available there; the standalone bigint reference remains
for offline vectors and research.
`tls13_close` sends an encrypted TLS `close_notify` before closing the socket
after a completed handshake.
Client trust roots can be supplied as parsed X.509 records or DER certificates;
an empty list selects the system root store.

After accepting a TCP connection, call
`tls13_server_handshake(peer_fd, certificate_chain_der, private_key_pem,
signature_scheme, alpn, timeout_ms, suite_preference)` from `core.os.net`.
The signature scheme is optional; omit it or pass `0` to select the first
scheme supported by both the leaf certificate key and the peer's
`signature_algorithms` extension. Pass a concrete TLS scheme to require that
scheme.
The final suite preference is optional and defaults to AES-128-GCM,
ChaCha20-Poly1305, then AES-256-GCM. On success, use the returned session with
the application read/write functions and close it with `tls13_close`.

The handshake has end-to-end loopback coverage for certificate validation,
CertificateVerify, ALPN, Finished messages, and bidirectional application data.
The signer probe also completes a full handshake with a restricted RSA-PSS
certificate and `rsa_pss_pss_sha256`, exercising its SPKI restrictions,
certificate signature, CertificateVerify, and application records together.
Each TLS session accepts at most 1,024 KeyUpdate messages per direction; an
over-limit peer update fails the connection before traffic keys are changed.
KeyUpdate wipes the old record key and IV in each direction after its final
use. TLS also wipes handshake record keys when installing application keys.
SSH close and error cleanup erase the original session key and IV buffers in
place, so existing references see the erased bytes.
The server probes verify interoperability in both directions with OpenSSL and
Go `crypto/tls`: the external clients validate the Ny server, and the Ny
client validates each external server. They cover trust-anchor and hostname
checks, TLS 1.3, ALPN negotiation, and bidirectional application data.
TLS server CertificateVerify signing uses Ny's native fixed-limb Ed25519 path
for `ed25519` and OpenSSL EVP for ECDSA P-256/P-384/P-521 and RSA-PSS with
SHA-256, SHA-384, or SHA-512. ECDSA P-521 uses `ecdsa_secp521r1_sha512`; the
focused TLS probe parses its SPKI and verifies its CertificateVerify signature.
The Ed25519 signer self-checks with the existing Ny verifier, whose arithmetic
is not audited as constant-time. Its native-only loopback, Go-client, and
OpenSSL-client TLS probes pass. The standalone RFC 8032 signing vector passes
on the default AOT and LLVM AOT routes. Before sending the handshake flight,
the server verifies its generated signature against the leaf certificate,
so a mismatched key and certificate fail closed. RSA-PSS-RSAE schemes require a
general RSA key; RSA-PSS-PSS schemes require an RSA-PSS key, and the verifier
enforces any hash, MGF, and minimum-salt restrictions in its
SubjectPublicKeyInfo. This is a low-level accepted-socket TLS implementation;
it does not provide listener management, client-certificate authentication,
session resumption, or early data.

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
