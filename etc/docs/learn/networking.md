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
| Browser fetch or WebSocket | Browser host APIs | Permissions, origin policy, and server availability apply. See [Browser](rendering.md#browser-and-webassembly). |

## LAN games and push-to-talk

`core.os.net.lan` sends latest-state UDP messages on trusted IPv4 networks.
For self-hosting, use `host(port,ip,limit)`, `client(ip,port)`, `send`,
`broadcast`, `poll` and `close`. The host accepts up to 64 peers and expires
idle addresses after 30 seconds. A client sends its first input to peer 1.
For direct peer-to-peer play, every participant binds a port and lists the
other endpoints in `mesh(port,endpoints,ip)`. Peer IDs are local to the list.
The default bind address is loopback. A failed open returns an empty dictionary.

The Museum supports direct peers. Run the following in separate terminals
on one machine. For two machines, replace each bind address with that
machine's LAN address and the peer address with the other machine's address.

```sh
NY_LAN_BIND=127.0.0.1 NY_LAN_PORT=41001 NY_LAN_PEERS=127.0.0.1:41002 NY_LAN_VOICE=1 NY_PLAY=1 ny core/os/render/viewer/play/museum/game.ny --engine --museum-lab
NY_LAN_BIND=127.0.0.1 NY_LAN_PORT=41002 NY_LAN_PEERS=127.0.0.1:41001 NY_LAN_VOICE=1 NY_PLAY=1 ny core/os/render/viewer/play/museum/game.ny --engine --museum-lab
```

List up to 16 peers separated by commas. Without a peer list the Museum
opens no network session. Hold **I** in focused play to talk. Release it to
close capture. Microphone input requires Linux ALSA and explicit
`NY_LAN_VOICE=1`. The Game panel has per-peer mute controls. Voice and
remote position markers follow players in the same scene. Only position
and facing are shared. Damage, objects and inventory remain local.

For a custom game, `core.os.net.presence.open` takes the same arguments as
`mesh`. Call `tick(room,zone,[x,y,z],yaw,dt)` each frame with a numeric zone,
yaw in degrees and time in seconds. Use `peers(room,zone)` for interpolated
poses. The first four entries in each peer's `p` are x, y, z and yaw.
`talk(room,held,pcm)` takes one 20 ms frame of 16 kHz signed 16-bit
little-endian mono PCM. `listen(peer)` pulls one frame from a queue capped at
five frames. `spatial` gives gain and pan. The Museum uses
`core.os.sound.game.intercom` for capture and playback. Close the intercom
before the room.

UDP messages may be dropped, and stale sequence numbers are discarded.
The maximum payload is 1,184 bytes. Traffic is unencrypted and unauthenticated.
Use a trusted private network. There is no account service, relay, NAT traversal
or automatic discovery.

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

TLS 1.3 AES-GCM records use the Ny AES-GCM implementation. Decryption authenticates the complete GCM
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

QUIC packet protection and QPACK have local regression fixtures. The manual
probe in `etc/labs/tests/code/probes/net/quic-client.ny` completed TLS 1.3 and an HTTP/3
request against `cloudflare-quic.com`; it validated the response body against
an independently fetched body. The probe takes a peer IPv4 address, UDP port,
PEM trust bundle or `-` for an empty root set, hostname, request path, and
expected body (or `@path` to preserve trailing newlines). Append `retry` to
require a validated QUIC Retry. A broader peer matrix and loss/interleaving
coverage remain outstanding.

## Security verification boundaries

The focused offline network probe set covers RFC 8448's simple 1-RTT X25519
agreement and TLS 1.3 key-schedule known answers, plus RFC known-answer vectors
for the other primitives and the pinned Wycheproof AES-GCM, ChaCha20-Poly1305,
ECDSA P-256/P-384, Ed25519,
X25519, RSA-PKCS#1 v1.5, and RSA-PSS suites, parser mutation smoke tests, and
local TLS/HTTP/2 integration. The QUIC grammar corpus includes valid and
corrupted Retry packets plus valid, truncated, and tampered address tokens;
its fuzzer exercises datagram splitting and Retry/token validation. The
HTTP/2 grammar fuzzer sends its seeded and
mutated inputs through frame/settings, client, and stateful server decoders,
including split-feed input. The shared HTTP/1 fuzz target now sends its seeded
and mutated inputs through the standalone response-head and chunked-body
decoders as well as the streaming response parser. The X.509 fuzz target also includes valid CRL
DER and PEM seeds and feeds mutations to both parsers. The Go `crypto/x509`
differential runs the same
173 supported x509-limbo server cases through both verifiers, plus generated
leaf/intermediate/root chains and hostname, time, and trust-store variations.
It prints each disagreement and fails on any case without an explicit policy
classification. Current differences cover Go's stricter self-issued pathLen
handling, Go's more permissive
criticality, AKI/SKI, serial, SAN, EKU, and root/key-usage behavior, its
quadratic NameConstraints guard, and Ny's stricter WebPKI weak-key,
NameConstraints, and wildcard-host policies.

The pinned x509-limbo asset contains 208 server cases. The native path probe
executes 127 RFC/weak-key cases using the presented intermediate set; 126
agree with the corpus. One case expects a no-op for an unsupported critical
`otherName` NameConstraints subtree, which Ny rejects fail-closed. The Go
differential also checks 46 WebPKI cases, including malformed AIA (now rejected
by Ny). It reports explicit policy differences for WebPKI key strength,
NameConstraints, and wildcard hostname handling. The other
35 cases exercise chain or depth limits, CRL-based revocation, and KeyUsage.
NameConstraints now includes `directoryName` subtree checks: RDN order is
preserved, AVAs within an RDN compare independent of order, and common ASCII
DirectoryString attributes use case and whitespace normalization. Unsupported
cross-encoding values fail closed. Ny now has a
bounded structural DER/PEM CRL parser with regression coverage; CRL signature
authentication, issuer and time policy, and revocation enforcement are still
available through `x509_verify_chain_with_crls` and the additive
`tls13_client_handshake_with_crls` entry point. HTTP client options accept a
`crls` list of parsed CRLs to require revocation checks. The QUIC TLS path
also accepts an optional parsed `crls` list as the final argument to
`quic_tls_udp_handshake`; its certificate-message and packet paths apply the
same verifier. The verifier fails closed if a presented non-anchor certificate
has no fresh, authenticated CRL coverage for every applicable reason from its
selected issuer, or if its serial appears on any covering CRL. Delta processing
is supported when the caller provides exactly one fresh full-reason complete
base CRL and may provide fresh delta CRLs for the same issuer and key. The
verifier checks the base and delta CRL numbers, chooses the current delta with
the latest `thisUpdate` (using the greater CRL number to break timestamp ties), merges
new revocations, and applies `removeFromCRL`. Conflicting candidates with the
same timestamp and CRL number, stale candidates, and invalid signatures fail
closed. The input list is capped at 64 CRLs. The parsers retain validated
certificate distribution-point names, reasons, CRL issuer names, and critical
CRL issuing-distribution-point flags. The verifier matches direct CRLs against
distribution-point names and user/CA scope. It combines authenticated,
non-overlapping reason partitions and requires their union to cover every
reason requested by the certificate; incomplete or overlapping coverage fails
closed. ReasonFlags are decoded as ASN.1 MSB-first named bits, with reserved
bit zero and non-canonical encodings rejected. Delta CRLs are currently
accepted only with full-scope complete CRLs and must match the complete CRL's
IDP scope. CRL fetching, indirect CRLs,
cRLIssuer, and FreshestCRL delta discovery remain unsupported and fail closed.
GeneralName matching currently
requires matching tag and encoded value, so semantically equivalent values
with different encodings can be rejected. Revoked-entry
`reasonCode` and `invalidityDate` extensions
are parsed; unsupported critical entry extensions and `certificateIssuer`
are rejected. CRLNumber supports the RFC 5280 maximum of 20 value octets.
The native HTTP/2 module has a bounded request decoder and response frame
encoder with per-stream request headers, body, reset, and flow-control state,
up to a fixed stream-count limit. A feed returns each completed request header
block separately. It validates request pseudoheader order and required fields,
field names, `Host`/`:authority` agreement, connection-specific fields, and
Content-Length; trailing HEADERS are kept apart
from the initial headers and may not contain pseudoheaders. It has no socket/TLS
listener. The repository does not currently define an `h2spec` harness, and
`h2spec` is not installed in the validated environment, so no `h2spec`
conformance result is claimed. The decoder validates the client preface,
requires initial SETTINGS, acknowledges SETTINGS and PING, decodes padded or
prioritized HEADERS plus CONTINUATION, accumulates a bounded DATA body, and
tracks RST_STREAM, GOAWAY, and WINDOW_UPDATE state. The encoder emits bounded
HPACK response headers and DATA frames, applies the peer's connection and
stream windows, queues a body when credit runs out, and resumes it on
`WINDOW_UPDATE`. It serializes queued response bodies and refuses to replace
a body that is waiting for flow-control credit. Response fields receive the
same lowercase, control-byte, connection-header, and Content-Length checks.
Unknown extension frames are ignored per RFC 9113. Full stream scheduling,
socket integration, and `h2spec` coverage remain outstanding. Ny has QUIC
client handshake support plus a stateless server Retry gate, but no QUIC server
transport or HTTP/3 serving path; consequently, there is no cross-implementation
QUIC interoperability suite yet. A live single-request HTTP/3 client smoke test
against Cloudflare completed successfully, including TLS/QUIC setup and response
body delivery; this does not cover Retry negotiation or interoperability across
multiple implementations.

On Linux with OpenSSL 3+, Nytrix has native TLS 1.3 client and server
handshakes over connected TCP sockets. The server verifies that the unencrypted
PEM private key matches the leaf certificate before sending its
CertificateVerify. Ed25519, ECDSA P-256/P-384/P-521, and RSA-PSS signing use Ny
implementations.
The server negotiates X25519 and AES-128-GCM, AES-256-GCM, or
ChaCha20-Poly1305, then exposes `tls13_read_application`,
`tls13_write_application`, and `tls13_close` for the established session.
AES-GCM uses the Ny bitsliced AES path for all supported records.
ChaCha20-Poly1305 uses the constant-time tag check and wipes its per-record
one-time key and working ChaCha state after use.
TLS X25519 public keys and shared secrets use Ny's fixed-workspace Montgomery
ladder, with secret scalar and workspace buffers wiped before release. P-256
HelloRetryRequest key exchange now uses Ny's fixed-width ECDH on every target;
the client advertises both X25519 and P-256. Native Ed25519, P-256, P-384,
and P-521 CertificateVerify signing do not use EVP. The fixed-limb P-384 and
P-521 signers use RFC 6979 with SHA-384 and
SHA-512 respectively. Their RFC 6979 public-key and signature vectors pass;
fixed-size nonce, arithmetic, and HMAC temporaries use the runtime volatile
secure-zero primitive. The complete signing path still needs an independent
secret-lifetime audit.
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
TLS server CertificateVerify signing uses Ny's native Ed25519, P-256, P-384,
P-521, and RSA-PSS paths. Native RSA-PSS uses
fresh OS-CSPRNG salts and self-verifies each signature. Its private modular
exponentiation currently uses variable-time bigint operations, so it does not
yet meet constant-time requirements for production online private keys. ECDSA
P-521 uses `ecdsa_secp521r1_sha512`; its focused loopback probe parses the P-521
private key, verifies CertificateVerify against the certificate SPKI, and
completes bidirectional TLS application data.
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
- [Browser and WebAssembly](rendering.md#browser-and-webassembly) — check browser host and permissions.
- [Testing](debugging.md#testing) — exercise error and timeout paths.
- Network transport boundaries and parser invariants are documented beside the
  relevant modules in `core/os/net/`; see [Testing](debugging.md#testing) for verification guidance.
