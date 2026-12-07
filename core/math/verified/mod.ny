;; Pure Nytrix Verified Cryptography Suite Facade
module core.math.verified(
   aes_gcm_encrypt, aes_gcm_decrypt,
   chacha20_poly1305_encrypt, chacha20_poly1305_decrypt,
   x25519_public_key, x25519_scalarmult, x25519_shared_secret,
   ecdsa_p256_public_key, ecdsa_p256_sign, ecdsa_p256_verify, ecdsa_p256_verify_der,
   ed25519_public_key, ed25519_sign, ed25519_verify,
   rsa_pss_sign, rsa_pss_verify,
   hkdf_extract, hkdf_expand, hkdf, hkdf_expand_label
)

use core
use core.math.verified.aes_gcm (v_aes_gcm_encrypt, v_aes_gcm_decrypt)
use core.math.verified.chacha20_poly1305 (v_chacha20_poly1305_encrypt, v_chacha20_poly1305_decrypt)
use core.math.verified.x25519 (v_x25519_public_key, v_x25519_scalarmult, v_x25519_shared_secret)
use core.math.verified.ecdsa_p256 (v_ecdsa_p256_public_key, v_ecdsa_p256_sign_rfc6979, v_ecdsa_p256_verify, v_ecdsa_p256_verify_der)
use core.math.verified.ed25519 (v_ed25519_public_key, v_ed25519_sign, v_ed25519_verify)
use core.math.verified.rsa_pss (v_rsa_pss_sign, v_rsa_pss_verify)
use core.math.verified.hkdf (v_hkdf_extract, v_hkdf_expand, v_hkdf, v_hkdf_expand_label)

fn aes_gcm_encrypt(any key, any iv, any aad, any pt) dict { v_aes_gcm_encrypt(key, iv, aad, pt) }

fn aes_gcm_decrypt(any key, any iv, any aad, any ct, any tag) dict { v_aes_gcm_decrypt(key, iv, aad, ct, tag) }

fn chacha20_poly1305_encrypt(any key, any nonce, any aad, any pt) dict { v_chacha20_poly1305_encrypt(key, nonce, aad, pt) }

fn chacha20_poly1305_decrypt(any key, any nonce, any aad, any ct, any tag) dict { v_chacha20_poly1305_decrypt(key, nonce, aad, ct, tag) }

fn x25519_public_key(any priv) list<int> { v_x25519_public_key(priv) }

fn x25519_scalarmult(any priv, any pub) list<int> { v_x25519_scalarmult(priv, pub) }

fn x25519_shared_secret(any priv, any peer_pub) dict { v_x25519_shared_secret(priv, peer_pub) }

fn ecdsa_p256_public_key(any priv) list<int> { v_ecdsa_p256_public_key(priv) }

fn ecdsa_p256_sign(any priv, list<int> msg_hash32) dict { v_ecdsa_p256_sign_rfc6979(priv, msg_hash32) }

fn ecdsa_p256_verify(any msg_hash32, any r, any s, list<int> pub) bool { v_ecdsa_p256_verify(msg_hash32, r, s, pub) }

fn ecdsa_p256_verify_der(any msg_hash32, list<int> der, list<int> pub) bool { v_ecdsa_p256_verify_der(msg_hash32, der, pub) }

fn ed25519_public_key(any seed32) list<int> { v_ed25519_public_key(seed32) }

fn ed25519_sign(any seed32, any msg) dict { v_ed25519_sign(seed32, msg) }

fn ed25519_verify(any pk, any msg, any sig) bool { v_ed25519_verify(pk, msg, sig) }

fn rsa_pss_sign(any msg, any d, any n, str alg="sha256", list<int> salt=[]) list<int> { v_rsa_pss_sign(msg, d, n, alg, salt) }

fn rsa_pss_verify(any msg, any sig, any e, any n, str alg="sha256", int s_len=-1) bool { v_rsa_pss_verify(msg, sig, e, n, alg, s_len) }

fn hkdf_extract(str alg, any salt, any ikm) list<int> { v_hkdf_extract(alg, salt, ikm) }

fn hkdf_expand(str alg, any prk, any info, int length) list<int> { v_hkdf_expand(alg, prk, info, length) }

fn hkdf(str alg, any salt, any ikm, any info, int length) dict { v_hkdf(alg, salt, ikm, info, length) }

fn hkdf_expand_label(str alg, any secret, str label, any context, int length) list<int> { v_hkdf_expand_label(alg, secret, label, context, length) }
