# Network parser mutators

These `.ny` files are deterministic in-process mutation drivers for network
parser probes. They are kept with the code probes; the flat binary inputs remain
in `etc/assets/dict/corpus/net/` so fuzz seeds stay data-only and easy to consume.

`ny-fuzz` is a C differential fuzzer, not a Ny-script runner. Run a Ny mutator
with the normal Nytrix executable, for example:

```sh
./build/release/ny etc/labs/tests/code/probes/net/fuzz/dns.ny
```

The X.509 mutator also reads `x509_valid.pem` from the flat corpus directory.
The DNS mutator reads its `.bin` packet seeds there. Do not move those seeds next
to the scripts; preserve the corpus's flat layout.

Run `protocols.ny` to exercise the combined network parser mutation sweep.
