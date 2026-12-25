;; Keywords: net network socket tcp udp http https server client requests curl remote tube process ssh tls transcript context os
;; Networking facade for HTTP requests, servers, sockets, tubes, remotes, and shared transport context.
;; Boundary: this module presents stable public operations. URI/DNS, socket I/O,
;; TLS/X.509, and HTTP codecs keep independent state and expose bounded helpers.
;; Keep parser fixtures deterministic; live-peer tests separately cover negotiation,
;; trust decisions, partial I/O, deadlines, and orderly teardown.
;; References:
;; - core.os
module core.os.net(
   server,
   htons, ipv4_parse, ipv4_format, gethostbyname, socket_connect, socket_bind, socket_bound_port, socket_accept, socket_accept_info,
   socket_set_timeout_ms, socket_set_recv_timeout_ms, socket_set_send_timeout_ms,
   read_socket, write_socket, read_socket_exact, write_socket_part,
   write_socket_all, write_socket_line, read_socket_until,
   socket_connect_async, socket_accept_async, read_socket_async,
   write_socket_part_async, write_socket_all_async, read_socket_until_async,
   close_socket,
   remote, connect, remote_retry, connect_retry, process, proc, shell, ssh,
   ssh_process, ssh_shell, tube, tube_fd, tube_process, tube_fixture,
   fixture, tube_replay, replay, transcript, transcript_text, tube_kind, fileno, pid, connected,
   context, set_context, set_default_level, default_level, set_level, set_log_level, log_level,
   set_verbose, verbose, set_chunk_size, set_timeout,
   buffered, unrecv, clean, send, sendline, send_after, sendafter,
   sendline_after, sendlineafter, recv, recvn, recv_line, recvline,
   recv_until, recvuntil, recv_all, recvall, expect, expect_map, shutdown_send, close,
   interactive,
   http_request_raw, http_request, http_request_url, http_request_url_parsed,
   http_get, http_post, http_put, http_delete,
   http_get_parsed, http_post_parsed, http_put_parsed, http_delete_parsed,
   http_get_url, http_get_url_parsed, http_parse_url, http_parse_url_ex,
   http_parse_query, http_parse_response,
   request, request_raw, prepare_request, requests_prepare,
   requests_get, requests_get_host, requests_get_parsed, requests_get_host_parsed,
   requests_post, requests_put, requests_delete, requests_post_raw,
   requests_put_raw, requests_delete_raw, requests_request, requests_request_raw,
   requests, requests_parse_url, requests_parse_url_ex, requests_parse_query,
   requests_parse_response,
   h1_parse_response_head, h1_chunked_new, h1_chunked_feed, h1_response_new,
   h1_response_feed, h1_pipeline_enqueue, h1_pipeline_pending, h1_pipeline_pop, h1_keep_alive,
   ftp_parse_reply, ftp_connect, ftp_command, ftp_login, ftp_starttls, ftp_pasv, ftp_active, ftp_port_argument,
   ftp_retr, ftp_stor, ftp_list, ftp_quit, ftp_close,
   gopher_parse_menu, gopher_fetch, gopher_fetch_item, gopher_selector,
   tftp_parse_packet, tftp_request, tftp_download, tftp_upload,
   mqtt_parse_packet, mqtt_encode_remaining, mqtt_connect_packet, mqtt_publish_packet,
   mqtt_connect, mqtt_publish, mqtt_subscribe, mqtt_ping, mqtt_close,
   smtp_parse_reply, smtp_connect, smtp_command, smtp_starttls, smtp_auth_plain,
   smtp_auth_login, smtp_send_mail, smtp_quit, smtp_close,
   imap_parse_line, imap_connect, imap_starttls, imap_command, imap_login,
   imap_select, imap_fetch, imap_store, imap_close,
   pop3_parse_status, pop3_connect, pop3_command, pop3_starttls, pop3_login,
   pop3_stat, pop3_retr, pop3_dele, pop3_quit, pop3_close,
   dict_parse_reply, dict_connect, dict_define, dict_match, dict_close,
   ldap_ber_tlv, ldap_parse_message, ldap_parse_result, ldap_parse_search_entry, ldap_bind_request, ldap_filter_encode, ldap_search_request, ldap_search_filter_request,
   ldap_connect, ldap_bind, ldap_search, ldap_search_filter, ldap_starttls, ldap_close,
   ws_accept_value, ws_new_key, ws_upgrade_request, ws_verify_upgrade,
   ws_parse_frame, ws_encode_frame, ws_new_decoder, ws_accept_frame, ws_client_connect,
   ws_write_message, ws_read_frame, ws_ping, ws_pong, ws_close,
   quic_varint_decode, quic_varint_encode, quic_varint_decode_bytes,
   quic_varint_encode_bytes, quic_parse_header,
   quic_initial_keys, quic_protect_initial, quic_unprotect_initial,
   quic_derive_packet_keys, quic_protect_packet, quic_unprotect_packet,
   quic_parse_long_header, quic_datagram_split, quic_crypto_frame_encode, quic_crypto_frame_parse,
   quic_retry_integrity_tag, quic_retry_validate, quic_retry_packet,
   quic_retry_token_issue, quic_retry_token_validate,
   quic_server_initial_gate,
   quic_transport_parameters_parse,
   quic_tls_client_state_new, quic_tls_accept_server_initial, quic_tls_accept_retry,
   quic_tls_accept_server_hello, quic_tls_accept_handshake_packet,
   quic_tls_accept_handshake_message, quic_tls_client_finished_packet,
   quic_tls_udp_handshake,
   quic_stream_frame_encode, quic_stream_frame_parse, quic_client_initial,
   quic_udp_initial_exchange,
   quic_ack_encode, quic_ack_parse,
   quic_recovery_new, quic_recovery_track, quic_recovery_ack,
   quic_recovery_expired, quic_stream_store, quic_stream_read,
   quic_h3_accept_server_settings,
   qpack_static_entry, qpack_huffman_encode, qpack_huffman_decode,
   qpack_string_encode, qpack_string_decode, qpack_state_new,
   qpack_set_capacity, qpack_insert_literal, qpack_apply_encoder_stream,
   qpack_encode_field_section, qpack_decode_field_section,
   qpack_apply_decoder_stream, qpack_drain_encoder_stream,
   qpack_drain_decoder_stream,
   h3_parse_frame, h3_encode_frame,
   h3_settings_encode, h3_settings_parse, h3_qpack_encode_headers,
   h3_qpack_decode_headers, h3_encode_request, h3_response_new, h3_response_feed,
   h3_encode_request_qpack, h3_response_feed_qpack,
   h3_qpack_encoder_stream, h3_qpack_decoder_stream,
   quic_h3_request_packets,
   ssh_parse_identification, ssh_parse_packet, ssh_parse_kexinit, ssh_mpint,
   ssh_curve25519_shared, ssh_curve25519_exchange_hash, ssh_kdf_sha256,
   ssh_gcm_encrypt_packet, ssh_gcm_decrypt_packet,
   ssh_ed25519_fingerprint, ssh_verify_ed25519_host_signature, ssh_verify_ed25519_host_pin,
   ssh_handshake, ssh_connect, ssh_send, ssh_receive, ssh_close,
   ssh_channel_open_session, ssh_channel_request, ssh_channel_write, ssh_channel_read, ssh_channel_close,
   tls13_private_key_sign, tls13_signing_available, tls13_sign_certificate_verify, tls13_parse_client_hello,
   tls13_client_handshake, tls13_client_handshake_with_crls, tls13_server_handshake, tls13_write_application, tls13_read_application,
   tls13_key_update, tls13_close,
   sftp_parse_packet, sftp_init_packet, sftp_request_packet, sftp_open_request, sftp_read_request,
   sftp_write_request, sftp_close_request, sftp_parse_status, sftp_parse_handle, sftp_parse_data, sftp_string,
   sftp_start, sftp_client_open, sftp_client_read, sftp_client_write, sftp_client_close,
   sftp_download_file, sftp_upload_file, sftp_shutdown,
   fetch_available, fetch_request, fetch_request_raw, fetch_get, fetch_body
)

use core.os.net.socket as sock
use core.os.net.context as netctx
use core.os.net.remote as rem
use core.os.net.http as http
use core.os.net.requests as req
use core.os.net.fetch as fetch
use core.os.net.h1 as h1
use core.os.net.ftp as ftp
use core.os.net.gopher as gopher
use core.os.net.tftp as tftp
use core.os.net.mqtt as mqtt
use core.os.net.smtp as smtp
use core.os.net.imap as imap
use core.os.net.pop3 as pop3
use core.os.net.dict as dictproto
use core.os.net.ldap as ldap
use core.os.net.ws as ws
use core.os.net.quic as quic
use core.os.net.h3 as h3
use core.os.net.qpack as qpackmod
use core.os.net.ssh as ssh
use core.os.net.sftp as sftp
use core.os.net.sign as signmod
use core.os.net.tls13 (tls13_sign_certificate_verify, tls13_parse_client_hello,
   tls13_client_handshake as _tls13_client_handshake,
   tls13_client_handshake_with_crls as _tls13_client_handshake_with_crls,
   tls13_server_handshake as _tls13_server_handshake,
   tls13_write_application as _tls13_write_application,
   tls13_read_application as _tls13_read_application,
   tls13_key_update as _tls13_key_update, tls13_close as _tls13_close)
use core.math.bin (bytes_to_str)
use core.os.net.err (NET_EINVAL, NET_EPROTO, NET_EOVERFLOW)
use core
use core.os.net.server as server

fn htons(int x) { return sock.htons(x) }

fn tls13_private_key_sign(str private_key_pem, list message, int scheme) dict {
   signmod.tls13_private_key_sign(private_key_pem,message,scheme)
}

fn tls13_signing_available() bool { signmod.tls13_signing_available() }

fn tls13_client_handshake(int fd, str host, list roots=[], str alpn_preference="h2", int timeout_ms=10000) dict {
   _tls13_client_handshake(fd,host,roots,alpn_preference,timeout_ms)
}

fn tls13_client_handshake_with_crls(int fd, str host, list roots, list crls,
   str alpn_preference="h2", int timeout_ms=10000) dict {
   _tls13_client_handshake_with_crls(fd,host,roots,crls,alpn_preference,timeout_ms)
}

fn tls13_server_handshake(int fd, list cert_chain, str private_key_pem, int scheme=0,
   str alpn_preference="none", int timeout_ms=10000,list suite_preference=[]) dict {
   _tls13_server_handshake(fd,cert_chain,private_key_pem,scheme,alpn_preference,timeout_ms,suite_preference)
}

fn tls13_write_application(int fd, dict session, list plaintext, int content_type=23) dict {
   _tls13_write_application(fd,session,plaintext,content_type)
}

fn tls13_read_application(int fd, dict session) dict { _tls13_read_application(fd,session) }

fn tls13_key_update(int fd, dict session, list message) dict { _tls13_key_update(fd,session,message) }

fn tls13_close(int fd, dict session) dict { _tls13_close(fd,session) }

fn ipv4_parse(str s) { return sock.ipv4_parse(s) }

fn ipv4_format(int ip) { return sock.ipv4_format(ip) }

fn gethostbyname(str name) { return sock.gethostbyname(name) }

fn socket_connect(str host, int port) { return sock.socket_connect(host, port) }

fn socket_connect_async(str host, int port) { return sock.socket_connect_async(host, port) }

fn socket_bind(str host, int port) { return sock.socket_bind(host, port) }

fn socket_bound_port(int fd) { return sock.socket_bound_port(fd) }

fn socket_accept(int fd) { return sock.socket_accept(fd) }

fn socket_accept_info(int fd) { return sock.socket_accept_info(fd) }

fn socket_accept_async(int fd) { return sock.socket_accept_async(fd) }

fn socket_set_timeout_ms(int fd, int timeout_ms) { return sock.socket_set_timeout_ms(fd, timeout_ms) }

fn socket_set_recv_timeout_ms(int fd, int timeout_ms) { return sock.socket_set_recv_timeout_ms(fd, timeout_ms) }

fn socket_set_send_timeout_ms(int fd, int timeout_ms) { return sock.socket_set_send_timeout_ms(fd, timeout_ms) }

fn read_socket(int fd, int max_len) { return sock.read_socket(fd, max_len) }

fn read_socket_async(int fd, int max_len) { return sock.read_socket_async(fd, max_len) }

fn write_socket(int fd, any data) { return sock.write_socket(fd, data) }

fn read_socket_exact(int fd, int want_len) { return sock.read_socket_exact(fd, want_len) }

fn write_socket_part(int fd, any data, int off, int size=-1) { return sock.write_socket_part(fd, data, off, size) }

fn write_socket_part_async(int fd, any data, int off, int size=-1) { return sock.write_socket_part_async(fd, data, off, size) }

fn write_socket_all(int fd, any data) { return sock.write_socket_all(fd, data) }

fn write_socket_all_async(int fd, any data) { return sock.write_socket_all_async(fd, data) }

fn write_socket_line(int fd, any data) { return sock.write_socket_line(fd, data) }

fn read_socket_until(int fd, any needle, int max_bytes=65536) { return sock.read_socket_until(fd, needle, max_bytes) }

fn read_socket_until_async(int fd, any needle, int max_bytes=65536) { return sock.read_socket_until_async(fd, needle, max_bytes) }

fn close_socket(int fd) { return sock.close_socket(fd) }

fn remote(str host, int port, str level="", int timeout_ms=-1, int chunk_size=0) { return rem.remote(host, port, level, timeout_ms, chunk_size) }

fn connect(str host, int port, str level="", int timeout_ms=-1, int chunk_size=0) { return rem.connect(host, port, level, timeout_ms, chunk_size) }

fn remote_retry(str host, int port, int retries=20, int delay_ms=50, str level="", int timeout_ms=-1, int chunk_size=0) { return rem.remote_retry(host, port, retries, delay_ms, level, timeout_ms, chunk_size) }

fn connect_retry(str host, int port, int retries=20, int delay_ms=50, str level="", int timeout_ms=-1, int chunk_size=0) { return rem.connect_retry(host, port, retries, delay_ms, level, timeout_ms, chunk_size) }

fn process(str path, list args=[], str level="", int timeout_ms=-1, int chunk_size=0) { return rem.process(path, args, level, timeout_ms, chunk_size) }

fn proc(str path, list args=[], str level="", int timeout_ms=-1, int chunk_size=0) { return rem.proc(path, args, level, timeout_ms, chunk_size) }

fn shell(str command, str level="", int timeout_ms=-1, int chunk_size=0) { return rem.shell(command, level, timeout_ms, chunk_size) }

fn ssh(str host, str user="", int port=22, any command="", list options=[], str level="", int timeout_ms=-1, int chunk_size=0) { return rem.ssh(host, user, port, command, options, level, timeout_ms, chunk_size) }

fn ssh_process(str host, list command=[], str user="", int port=22, list options=[], str level="", int timeout_ms=-1, int chunk_size=0) { return rem.ssh_process(host, command, user, port, options, level, timeout_ms, chunk_size) }

fn ssh_shell(str host, str user="", int port=22, list options=[], str level="", int timeout_ms=-1, int chunk_size=0) { return rem.ssh_shell(host, user, port, options, level, timeout_ms, chunk_size) }

fn tube(int fd) { return rem.tube(fd) }

fn tube_fd(int fd, str host="", int port=0, str level="", int timeout_ms=-1, int chunk_size=0) { return rem.tube_fd(fd, host, port, level, timeout_ms, chunk_size) }

fn tube_process(any p, str name="process", str level="", int timeout_ms=-1, int chunk_size=0) { return rem.tube_process(p, name, level, timeout_ms, chunk_size) }

fn tube_fixture(any data="", str level="", int chunk_size=0) { return rem.tube_fixture(data, level, chunk_size) }

fn fixture(any data="", str level="", int chunk_size=0) { return rem.fixture(data, level, chunk_size) }

fn tube_replay(list rows, str level="", int chunk_size=0) { return rem.tube_replay(rows, level, chunk_size) }

fn replay(list rows, str level="", int chunk_size=0) { return rem.replay(rows, level, chunk_size) }

fn transcript(any io) { return rem.transcript(io) }

fn transcript_text(any io) { return rem.transcript_text(io) }

fn tube_kind(any io) { return rem.tube_kind(io) }

fn fileno(any io) { return rem.fileno(io) }

fn pid(any io) { return rem.pid(io) }

fn connected(any io) { return rem.connected(io) }

fn context(any log_level="") { return netctx.context(log_level) }

fn set_context(any options=0) { return netctx.set_context(options) }

fn set_default_level(any level="debug") { return netctx.set_default_level(level) }

fn default_level() { return netctx.default_level() }

fn set_level(any io, str level="debug") { return rem.set_level(io, level) }

fn set_log_level(any io, str level="debug") { return rem.set_log_level(io, level) }

fn log_level(any io) { return rem.log_level(io) }

fn set_verbose(any io, bool on=true) { return rem.set_verbose(io, on) }

fn verbose(any io, bool on=true) { return rem.verbose(io, on) }

fn set_chunk_size(any io, int n) { return rem.set_chunk_size(io, n) }

fn set_timeout(any io, int timeout_ms) { return rem.set_timeout(io, timeout_ms) }

fn buffered(any io) { return rem.buffered(io) }

fn unrecv(any io, any data) { return rem.unrecv(io, data) }

fn clean(any io) { return rem.clean(io) }

fn send(any io, any data) { return rem.send(io, data) }

fn sendline(any io, any data="") { return rem.sendline(io, data) }

fn send_after(any io, any needle, any data, int max_bytes=65536) { return rem.send_after(io, needle, data, max_bytes) }

fn sendafter(any io, any needle, any data, int max_bytes=65536) { return rem.sendafter(io, needle, data, max_bytes) }

fn sendline_after(any io, any needle, any data, int max_bytes=65536) { return rem.sendline_after(io, needle, data, max_bytes) }

fn sendlineafter(any io, any needle, any data, int max_bytes=65536) { return rem.sendlineafter(io, needle, data, max_bytes) }

fn recv(any io, int n=4096) { return rem.recv(io, n) }

fn recvn(any io, int n) { return rem.recvn(io, n) }

fn recv_line(any io, bool keepends=true, int max_bytes=65536) { return rem.recv_line(io, keepends, max_bytes) }

fn recvline(any io, bool keepends=true, int max_bytes=65536) { return rem.recvline(io, keepends, max_bytes) }

fn recv_until(any io, any needle, bool drop=false, int max_bytes=65536) { return rem.recv_until(io, needle, drop, max_bytes) }

fn recvuntil(any io, any needle, bool drop=false, int max_bytes=65536) { return rem.recvuntil(io, needle, drop, max_bytes) }

fn recv_all(any io, int max_bytes=65536) { return rem.recv_all(io, max_bytes) }

fn recvall(any io, int max_bytes=65536) { return rem.recvall(io, max_bytes) }

fn expect(any io, any needles, int max_bytes=65536) { return rem.expect(io, needles, max_bytes) }

fn expect_map(any io, any mapping, int max_bytes=65536) { return rem.expect_map(io, mapping, max_bytes) }

fn shutdown_send(any io) { return rem.shutdown_send(io) }

fn close(any io) { return rem.close(io) }

fn interactive(any io, int max_read=4096) { return rem.interactive(io, max_read) }

fn http_request_raw(str method, str host, int port, str path, any data=0, any headers=0) { return http.http_request_raw(method, host, port, path, data, headers) }

fn http_request(str method, str host, int port, str path, any data=0, any headers=0) { return http.http_request(method, host, port, path, data, headers) }

fn http_request_url(str method, str url, any data=0, any headers=0) { return http.http_request_url(method, url, data, headers) }

fn http_request_url_parsed(str method, str url, any data=0, any headers=0) { return http.http_request_url_parsed(method, url, data, headers) }

fn http_get(str host, int port, str path="/", any headers=0) { return http.http_get(host, port, path, headers) }

fn http_post(str host, int port, str path, any body="", any headers=0) { return http.http_post(host, port, path, body, headers) }

fn http_put(str host, int port, str path, any body="", any headers=0) { return http.http_put(host, port, path, body, headers) }

fn http_delete(str host, int port, str path, any headers=0) { return http.http_delete(host, port, path, headers) }

fn http_get_parsed(str host, int port, str path="/", any headers=0) { return http.http_get_parsed(host, port, path, headers) }

fn http_post_parsed(str host, int port, str path, any body="", any headers=0) { return http.http_post_parsed(host, port, path, body, headers) }

fn http_put_parsed(str host, int port, str path, any body="", any headers=0) { return http.http_put_parsed(host, port, path, body, headers) }

fn http_delete_parsed(str host, int port, str path, any headers=0) { return http.http_delete_parsed(host, port, path, headers) }

fn http_get_url(str url, any headers=0) { return http.http_get_url(url, headers) }

fn http_get_url_parsed(str url, any headers=0) { return http.http_get_url_parsed(url, headers) }

fn http_parse_url(str url) { return http.http_parse_url(url) }

fn http_parse_url_ex(str url) { return http.http_parse_url_ex(url) }

fn http_parse_query(str q) { return http.http_parse_query(q) }

fn http_parse_response(str raw) { return http.http_parse_response(raw) }

fn h1_parse_response_head(str raw) dict { return h1.h1_parse_response_head(raw) }

fn h1_chunked_new(int max_body=67108864) dict { return h1.h1_chunked_new(max_body) }

fn h1_chunked_feed(dict decoder, str data, bool eof=false) dict { return h1.h1_chunked_feed(decoder, data, eof) }

fn h1_response_new(str method="GET", int max_header=65536, int max_body=67108864) dict {
   return h1.h1_response_new(method, max_header, max_body)
}

fn h1_response_feed(dict state, str data, bool eof=false) dict { return h1.h1_response_feed(state, data, eof) }

fn h1_pipeline_enqueue(dict state, str method) dict { return h1.h1_pipeline_enqueue(state, method) }

fn h1_pipeline_pending(dict state) int { return h1.h1_pipeline_pending(state) }

fn h1_pipeline_pop(dict state) dict { return h1.h1_pipeline_pop(state) }

fn h1_keep_alive(str protocol, str connection="") bool { return h1.h1_keep_alive(protocol, connection) }

fn ftp_parse_reply(str raw) dict { return ftp.ftp_parse_reply(raw) }

fn ftp_connect(str host, int port=21, int timeout_ms=10000, bool implicit_tls=false) dict { return ftp.ftp_connect(host, port, timeout_ms, implicit_tls) }

fn ftp_command(dict session, str command, str argument="") dict { return ftp.ftp_command(session, command, argument) }

fn ftp_login(dict session, str user, str password) dict { return ftp.ftp_login(session, user, password) }

fn ftp_starttls(dict session) dict { return ftp.ftp_starttls(session) }

fn ftp_pasv(dict session) dict { return ftp.ftp_pasv(session) }

fn ftp_active(dict session, str local_ipv4, int port=0) dict { return ftp.ftp_active(session, local_ipv4, port) }

fn ftp_port_argument(str ipv4, int port) str { return ftp.ftp_port_argument(ipv4, port) }

fn ftp_retr(dict session, str path, int max_bytes=67108864) dict { return ftp.ftp_retr(session, path, max_bytes) }

fn ftp_stor(dict session, str path, str data, int max_bytes=67108864) dict { return ftp.ftp_stor(session, path, data, max_bytes) }

fn ftp_list(dict session, str path="", int max_bytes=67108864) dict { return ftp.ftp_list(session, path, max_bytes) }

fn ftp_quit(dict session) dict { return ftp.ftp_quit(session) }

fn ftp_close(dict session) dict { return ftp.ftp_close(session) }

fn gopher_parse_menu(str raw, int max_items=10000) dict { return gopher.gopher_parse_menu(raw, max_items) }

fn gopher_fetch(str host, str selector="", int port=70, int timeout_ms=10000, int max_bytes=8388608) dict {
   return gopher.gopher_fetch(host, selector, port, timeout_ms, max_bytes)
}

fn gopher_fetch_item(dict item, int timeout_ms=10000, int max_bytes=8388608) dict {
   return gopher.gopher_fetch_item(item, timeout_ms, max_bytes)
}

fn gopher_selector(str selector) str { return gopher.gopher_selector(selector) }

fn tftp_parse_packet(str packet) dict { return tftp.tftp_parse_packet(packet) }

fn tftp_request(int opcode, str filename, str mode="octet") str { return tftp.tftp_request(opcode, filename, mode) }

fn tftp_download(str host, str filename, int timeout_ms=3000, int max_bytes=16777216, int port=69) dict { return tftp.tftp_download(host, filename, timeout_ms, max_bytes, port) }

fn tftp_upload(str host, str filename, str data, int timeout_ms=3000, int port=69) dict { return tftp.tftp_upload(host, filename, data, timeout_ms, port) }

fn mqtt_parse_packet(str packet) dict { return mqtt.mqtt_parse_packet(packet) }

fn mqtt_encode_remaining(int n) str { return mqtt.mqtt_encode_remaining(n) }

fn mqtt_connect_packet(str client_id, int keepalive=60, bool clean=true) str { return mqtt.mqtt_connect_packet(client_id, keepalive, clean) }

fn mqtt_publish_packet(str topic, str payload, int qos=0, int packet_id=1, bool retain=false, bool dup=false) str { return mqtt.mqtt_publish_packet(topic, payload, qos, packet_id, retain, dup) }

fn mqtt_connect(str host, int port, str client_id, int keepalive=60, int timeout_ms=10000, bool secure=false) dict { return mqtt.mqtt_connect(host, port, client_id, keepalive, timeout_ms, secure) }

fn mqtt_publish(dict session, str topic, str payload, int qos=0, bool retain=false) dict { return mqtt.mqtt_publish(session, topic, payload, qos, retain) }

fn mqtt_subscribe(dict session, str topic, int qos=0) dict { return mqtt.mqtt_subscribe(session, topic, qos) }

fn mqtt_ping(dict session) dict { return mqtt.mqtt_ping(session) }

fn mqtt_close(dict session) dict { return mqtt.mqtt_close(session) }

fn smtp_parse_reply(str raw) dict { return smtp.smtp_parse_reply(raw) }

fn smtp_connect(str host, int port=25, int timeout_ms=10000) dict { return smtp.smtp_connect(host, port, timeout_ms) }

fn smtp_command(dict session, str command) dict { return smtp.smtp_command(session, command) }

fn smtp_starttls(dict session) dict { return smtp.smtp_starttls(session) }

fn smtp_auth_plain(dict session, str user, str password) dict { return smtp.smtp_auth_plain(session, user, password) }

fn smtp_auth_login(dict session, str user, str password) dict { return smtp.smtp_auth_login(session, user, password) }

fn smtp_send_mail(dict session, str from, str recipient, str body) dict { return smtp.smtp_send_mail(session, from, recipient, body) }

fn smtp_quit(dict session) dict { return smtp.smtp_quit(session) }

fn smtp_close(dict session) dict { return smtp.smtp_close(session) }

fn imap_parse_line(str line) dict { return imap.imap_parse_line(line) }

fn imap_connect(str host, int port=143, int timeout_ms=10000) dict { return imap.imap_connect(host, port, timeout_ms) }

fn imap_starttls(dict session) dict { return imap.imap_starttls(session) }

fn imap_command(dict session, str command, int max_lines=4096) dict { return imap.imap_command(session, command, max_lines) }

fn imap_login(dict session, str user, str password) dict { return imap.imap_login(session, user, password) }

fn imap_select(dict session, str mailbox="INBOX") dict { return imap.imap_select(session, mailbox) }

fn imap_fetch(dict session, str sequence="1:*", str items="(BODY.PEEK[])") dict { return imap.imap_fetch(session, sequence, items) }

fn imap_store(dict session, str sequence, str flags) dict { return imap.imap_store(session, sequence, flags) }

fn imap_close(dict session) dict { return imap.imap_close(session) }

fn pop3_parse_status(str line) dict { return pop3.pop3_parse_status(line) }

fn pop3_connect(str host, int port=110, int timeout_ms=10000) dict { return pop3.pop3_connect(host, port, timeout_ms) }

fn pop3_command(dict session, str command) dict { return pop3.pop3_command(session, command) }

fn pop3_starttls(dict session) dict { return pop3.pop3_starttls(session) }

fn pop3_login(dict session, str user, str password) dict { return pop3.pop3_login(session, user, password) }

fn pop3_stat(dict session) dict { return pop3.pop3_stat(session) }

fn pop3_retr(dict session, int message_id, int max_bytes=16777216) dict { return pop3.pop3_retr(session, message_id, max_bytes) }

fn pop3_dele(dict session, int message_id) dict { return pop3.pop3_dele(session, message_id) }

fn pop3_quit(dict session) dict { return pop3.pop3_quit(session) }

fn pop3_close(dict session) dict { return pop3.pop3_close(session) }

fn dict_parse_reply(str raw) dict { return dictproto.dict_parse_reply(raw) }

fn dict_connect(str host, int port=2628, int timeout_ms=10000) dict { return dictproto.dict_connect(host, port, timeout_ms) }

fn dict_define(dict session, str word, str database="*") dict { return dictproto.dict_define(session, word, database) }

fn dict_match(dict session, str word, str database="*", str strategy="exact") dict { return dictproto.dict_match(session, word, database, strategy) }

fn dict_close(dict session) dict { return dictproto.dict_close(session) }

fn ldap_ber_tlv(str data, int pos=0, int end=-1) dict { return ldap.ldap_ber_tlv(data, pos, end) }

fn ldap_parse_message(str data) dict { return ldap.ldap_parse_message(data) }

fn ldap_parse_result(dict message) dict { return ldap.ldap_parse_result(message) }

fn ldap_parse_search_entry(dict message) dict { return ldap.ldap_parse_search_entry(message) }

fn ldap_bind_request(int message_id, str dn, str password) str { return ldap.ldap_bind_request(message_id, dn, password) }

fn ldap_filter_encode(str filter) str { return ldap.ldap_filter_encode(filter) }

fn ldap_search_request(int message_id, str base, int scope, str attribute, str value, list attributes=[]) str { return ldap.ldap_search_request(message_id, base, scope, attribute, value, attributes) }

fn ldap_search_filter_request(int message_id, str base, int scope, str filter, list attributes=[]) str { return ldap.ldap_search_filter_request(message_id, base, scope, filter, attributes) }

fn ldap_connect(str host, int port=389, int timeout_ms=10000) dict { return ldap.ldap_connect(host, port, timeout_ms) }

fn ldap_bind(dict session, str dn, str password) dict { return ldap.ldap_bind(session, dn, password) }

fn ldap_search(dict session, str base, str attribute, str value, list attributes=[], int scope=2) dict { return ldap.ldap_search(session, base, attribute, value, attributes, scope) }

fn ldap_search_filter(dict session, str base, str filter, list attributes=[], int scope=2) dict { return ldap.ldap_search_filter(session, base, filter, attributes, scope) }

fn ldap_starttls(dict session) dict { return ldap.ldap_starttls(session) }

fn ldap_close(dict session) dict { return ldap.ldap_close(session) }

fn ws_accept_value(str key) str { return ws.ws_accept_value(key) }

fn ws_new_key() str { return ws.ws_new_key() }

fn ws_upgrade_request(str host, str path, str key) str { return ws.ws_upgrade_request(host, path, key) }

fn ws_verify_upgrade(str response, str key) dict { return ws.ws_verify_upgrade(response, key) }

fn ws_parse_frame(str input, bool from_server=true, int max_frame=16777216) dict { return ws.ws_parse_frame(input, from_server, max_frame) }

fn ws_encode_frame(int opcode, str payload, bool mask=true, list mask_key=[]) str { return ws.ws_encode_frame(opcode, payload, mask, mask_key) }

fn ws_new_decoder(int max_message=16777216) dict { return ws.ws_new_decoder(max_message) }

fn ws_accept_frame(dict state, dict frame) dict { return ws.ws_accept_frame(state, frame) }

fn ws_client_connect(str host, str path="/", int port=80, int timeout_ms=10000, bool secure=false) dict { return ws.ws_client_connect(host, path, port, timeout_ms, secure) }

fn ws_write_message(dict session, str payload, int opcode=1) dict { return ws.ws_write_message(session, payload, opcode) }

fn ws_read_frame(dict session, int max_frame=16777216) dict { return ws.ws_read_frame(session, max_frame) }

fn ws_ping(dict session, str payload="") dict { return ws.ws_ping(session, payload) }

fn ws_pong(dict session, str payload="") dict { return ws.ws_pong(session, payload) }

fn ws_close(dict session) dict { return ws.ws_close(session) }

fn quic_varint_decode(str data, int pos=0) dict { return quic.quic_varint_decode(data, pos) }

fn quic_varint_encode(int value) str { return quic.quic_varint_encode(value) }

fn quic_varint_decode_bytes(list data, int pos=0) dict {
   return quic.quic_varint_decode_bytes(data, pos)
}

fn quic_varint_encode_bytes(int value) list<int> {
   return quic.quic_varint_encode_bytes(value)
}

fn quic_parse_header(str packet) dict { return quic.quic_parse_header(packet) }

fn quic_parse_long_header(list packet) dict { return quic.quic_parse_long_header(packet) }

fn quic_retry_integrity_tag(list original_dcid, list retry_without_tag) list<int> {
   return quic.quic_retry_integrity_tag(original_dcid, retry_without_tag)
}

fn quic_retry_validate(list original_dcid, list packet) dict {
   return quic.quic_retry_validate(original_dcid, packet)
}

fn quic_retry_packet(list destination_cid, list source_cid, list token, list original_dcid) list<int> {
   return quic.quic_retry_packet(destination_cid, source_cid, token, original_dcid)
}

fn quic_retry_token_issue(list secret, str peer_ip, int peer_port, list original_dcid,
   int now_seconds,list retry_source_cid=[]) list<int> {
   return quic.quic_retry_token_issue(secret, peer_ip, peer_port, original_dcid,
      now_seconds,retry_source_cid)
}

fn quic_retry_token_validate(list secret, list token, str peer_ip, int peer_port,
   int now_seconds, int max_age_seconds=30) dict {
   return quic.quic_retry_token_validate(secret, token, peer_ip, peer_port, now_seconds, max_age_seconds)
}

fn quic_server_initial_gate(list secret,str peer_ip,int peer_port,list retry_scid,
   list packet,int now_seconds,int max_age_seconds=30) dict {
   return quic.quic_server_initial_gate(secret,peer_ip,peer_port,retry_scid,
      packet,now_seconds,max_age_seconds)
}

fn quic_transport_parameters_parse(list encoded,list original_dcid,
   list initial_source_cid,list retry_source_cid=[],bool retry_seen=false) dict {
   return quic.quic_transport_parameters_parse(encoded,original_dcid,
      initial_source_cid,retry_source_cid,retry_seen)
}

fn quic_tls_client_state_new(str host, list destination_cid, list source_cid) dict {
   return quic.quic_tls_client_state_new(host, destination_cid, source_cid)
}

fn quic_tls_accept_server_initial(dict state, list datagram) dict {
   return quic.quic_tls_accept_server_initial(state, datagram)
}

fn quic_tls_accept_retry(dict state, list packet) dict {
   return quic.quic_tls_accept_retry(state, packet)
}

fn quic_tls_accept_server_hello(dict state, list message) dict {
   return quic.quic_tls_accept_server_hello(state, message)
}

fn quic_tls_accept_handshake_message(dict state, list message, list roots=[], str host="", list crls=[]) dict {
   return quic.quic_tls_accept_handshake_message(state, message, roots, host, crls)
}

fn quic_tls_accept_handshake_packet(dict state, list datagram, list roots=[], str host="", list crls=[]) dict {
   return quic.quic_tls_accept_handshake_packet(state, datagram, roots, host, crls)
}

fn quic_tls_client_finished_packet(dict state) dict {
   return quic.quic_tls_client_finished_packet(state)
}

fn quic_tls_udp_handshake(int fd, str ip, int port, str host, list destination_cid,
   list source_cid, list roots=[], int timeout_ms=10000, list crls=[]) dict {
   return quic.quic_tls_udp_handshake(fd, ip, port, host, destination_cid,
      source_cid, roots, timeout_ms, crls)
}

fn quic_initial_keys(list destination_cid, bool server=false) dict {
   return quic.quic_initial_keys(destination_cid, server)
}

fn quic_protect_initial(list destination_cid, list source_cid, int packet_number,
   list plaintext, list token=[], bool server=false) dict {
   return quic.quic_protect_initial(destination_cid, source_cid, packet_number,
      plaintext, token, server)
}

fn quic_unprotect_initial(list destination_cid, list packet, bool server=false) dict {
   return quic.quic_unprotect_initial(destination_cid, packet, server)
}

fn quic_derive_packet_keys(int suite, list traffic_secret) dict {
   return quic.quic_derive_packet_keys(suite, traffic_secret)
}

fn quic_protect_packet(list key, list iv, list hp, list header, int packet_number,
   int packet_number_length, list plaintext,
   bool long_header=true, int suite=4865) dict {
   return quic.quic_protect_packet(key, iv, hp, header, packet_number,
      packet_number_length, plaintext, long_header, suite)
}

fn quic_unprotect_packet(list key, list iv, list hp, list packet, int pn_offset,
   bool long_header=true, int suite=4865, int largest_received=-1) dict {
   return quic.quic_unprotect_packet(key, iv, hp, packet, pn_offset, long_header,
      suite, largest_received)
}

fn quic_crypto_frame_encode(int offset, list data) list<int> {
   return quic.quic_crypto_frame_encode(offset, data)
}

fn quic_datagram_split(list datagram, int max_packets=16) dict {
   return quic.quic_datagram_split(datagram, max_packets)
}

fn quic_crypto_frame_parse(list payload, int pos=0) dict {
   return quic.quic_crypto_frame_parse(payload, pos)
}

fn quic_client_initial(str host, list destination_cid, list source_cid, int packet_number=0) dict {
   return quic.quic_client_initial(host, destination_cid, source_cid, packet_number)
}

fn quic_udp_initial_exchange(int fd, str ip, int port, str host, list destination_cid,
   list source_cid, int timeout_ms=3000) dict {
   return quic.quic_udp_initial_exchange(fd, ip, port, host, destination_cid, source_cid, timeout_ms)
}

fn quic_stream_frame_encode(int stream_id, int offset, list data, bool fin=false) list<int> {
   return quic.quic_stream_frame_encode(stream_id, offset, data, fin)
}

fn quic_stream_frame_parse(list payload, int pos=0) dict {
   return quic.quic_stream_frame_parse(payload, pos)
}

fn quic_ack_encode(int largest, int delay, int first_range, list ranges=[]) list<int> {
   return quic.quic_ack_encode(largest, delay, first_range, ranges)
}

fn quic_ack_parse(list frame) dict { return quic.quic_ack_parse(frame) }

fn quic_recovery_new(int pto_ms=1000) dict { return quic.quic_recovery_new(pto_ms) }

fn quic_recovery_track(dict recovery, int pn, list payload, int sent_at) dict {
   return quic.quic_recovery_track(recovery, pn, payload, sent_at)
}

fn quic_recovery_ack(dict recovery, list acked_packet_numbers, int ack_delay_ms=0) dict {
   return quic.quic_recovery_ack(recovery, acked_packet_numbers, ack_delay_ms)
}

fn quic_recovery_expired(dict recovery, int now_ms) dict {
   return quic.quic_recovery_expired(recovery, now_ms)
}

fn quic_stream_store(dict connection, int stream_id, list bytes) dict {
   return quic.quic_stream_store(connection, stream_id, bytes)
}

fn quic_stream_read(dict connection, int stream_id, int max_bytes=65536) dict {
   return quic.quic_stream_read(connection, stream_id, max_bytes)
}

fn qpack_static_entry(int index) dict { return qpackmod.qpack_static_entry(index) }

fn qpack_huffman_encode(str value) list<int> { return qpackmod.qpack_huffman_encode(value) }

fn qpack_huffman_decode(list input, int max_output=65536) dict {
   return qpackmod.qpack_huffman_decode(input, max_output)
}

fn qpack_string_encode(str value, bool use_huffman=true) list<int> {
   return qpackmod.qpack_string_encode(value, use_huffman)
}

fn qpack_string_decode(list input, int pos=0, int max_output=65536) dict {
   return qpackmod.qpack_string_decode(input, pos, max_output)
}

fn qpack_state_new(int max_capacity=0) dict { return qpackmod.qpack_state_new(max_capacity) }

fn qpack_set_capacity(dict state, int capacity) dict {
   return qpackmod.qpack_set_capacity(state, capacity)
}

fn qpack_insert_literal(dict state, str name, str value) dict {
   return qpackmod.qpack_insert_literal(state, name, value)
}

fn qpack_encode_field_section(dict state, int stream_id, list fields) dict {
   return qpackmod.qpack_encode_field_section(state, stream_id, fields)
}

fn qpack_decode_field_section(dict state, int stream_id, list block, int max_fields=256) dict {
   return qpackmod.qpack_decode_field_section(state, stream_id, block, max_fields)
}

fn qpack_apply_encoder_stream(dict state, list instructions) dict {
   return qpackmod.qpack_apply_encoder_stream(state, instructions)
}

fn qpack_apply_decoder_stream(dict state, list instructions) dict {
   return qpackmod.qpack_apply_decoder_stream(state, instructions)
}

fn qpack_drain_encoder_stream(dict state) dict {
   return qpackmod.qpack_drain_encoder_stream(state)
}

fn qpack_drain_decoder_stream(dict state) dict {
   return qpackmod.qpack_drain_decoder_stream(state)
}

fn h3_parse_frame(str stream, int pos=0, int max_frame=16777216) dict { return quic.h3_parse_frame(stream, pos, max_frame) }

fn h3_encode_frame(int typ, str payload) str { return quic.h3_encode_frame(typ, payload) }

fn h3_settings_encode(int qpack_capacity=0, int max_field_section=65536, int blocked_streams=0) str { return h3.h3_settings_encode(qpack_capacity, max_field_section, blocked_streams) }

fn h3_settings_parse(str payload) dict { return h3.h3_settings_parse(payload) }

fn h3_qpack_encode_headers(str method, str scheme, str authority, str path, list headers=[]) str { return h3.h3_qpack_encode_headers(method, scheme, authority, path, headers) }

fn h3_qpack_decode_headers(str block) dict { return h3.h3_qpack_decode_headers(block) }

fn h3_encode_request(str method, str authority, str path, str body="", list headers=[]) str { return h3.h3_encode_request(method, authority, path, body, headers) }

fn h3_response_new(int max_body=67108864) dict { return h3.h3_response_new(max_body) }

fn h3_response_feed(dict state, str data, bool fin=false) dict {
   return h3.h3_response_feed(state, data, fin)
}

fn h3_encode_request_qpack(dict qpack_state, int stream_id, str method, str authority,
   str path, str body="", list headers=[], bool include_encoder_stream_type=true) dict {
   return h3.h3_encode_request_qpack(qpack_state, stream_id, method, authority, path,
      body, headers, include_encoder_stream_type)
}

fn h3_response_feed_qpack(dict state, str data, bool fin, dict qpack_state, int stream_id) dict {
   return h3.h3_response_feed_qpack(state, data, fin, qpack_state, stream_id)
}

fn h3_qpack_encoder_stream(list instructions, bool include_stream_type=true) list<int> {
   return h3.h3_qpack_encoder_stream(instructions, include_stream_type)
}

fn h3_qpack_decoder_stream(list instructions, bool include_stream_type=true) list<int> {
   return h3.h3_qpack_decoder_stream(instructions, include_stream_type)
}

fn _net_h3_bytes(str value) list<int> {
   mut out=list(value.len)
   __list_set_len(out,value.len)
   mut i=0
   while i<value.len { out[i]=load8(value,i)&255 i+=1 }
   out
}

fn _net_quic_app_stream_packets(dict tls_state,dict keys,int stream_id,
   list data,bool fin,int first_packet_number) dict {
   def dcid=tls_state.get("server_cid",[])
   def suite=int(tls_state.get("suite",0))
   if dcid.len>20||stream_id<0||stream_id>4611686018427387903||
   first_packet_number<0||first_packet_number>65535 { return {"ok":false,"error":NET_EINVAL} }
   mut packets=[]
   mut offset=0
   mut pn=first_packet_number
   while offset<data.len {
      if pn>65535||packets.len>=4096 { return {"ok":false,"error":NET_EOVERFLOW} }
      mut count=data.len-offset
      if count>900 { count=900 }
      mut chunk=[]
      mut i=0
      while i<count { chunk=chunk.append(int(data[offset+i])&255) i+=1 }
      def final_chunk=offset+count==data.len
      def frame=quic.quic_stream_frame_encode(stream_id,offset,chunk,fin&&final_chunk)
      mut header=[0x40]
      header=_net_append_ints(header,dcid)
      def protected=quic.quic_protect_packet(keys.get("key",[]),keys.get("iv",[]),
         keys.get("hp",[]),header,pn,2,frame,false,suite)
      if !protected.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"packets":packets} }
      packets=packets.append(protected.get("packet",[]))
      pn+=1
      offset+=count
   }
   {"ok":true,"packets":packets,"next_packet_number":pn}
}

fn _net_append_ints(list<int> left,list<int> right) list<int> {
   mut out=left
   mut i=0
   while i<right.len { out=out.append(int(right[i])&255) i+=1 }
   out
}

fn quic_h3_accept_server_settings(dict tls_state,list stream_data,int stream_id=3) dict {
   "Validate the peer's HTTP/3 control stream and record QPACK encoder limits for later requests."
   if to_str(tls_state.get("stage",""))!="connected"||to_str(tls_state.get("alpn",""))!="h3"||
   stream_id!=3||stream_data.len>65536 { return {"ok":false,"error":NET_EINVAL,"tls_state":tls_state} }
   def stream_type=quic.quic_varint_decode_bytes(stream_data,0)
   if !stream_type.get("ok",false)||int(stream_type.get("value",-1))!=0 {
      return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state}
   }
   def frame_type=quic.quic_varint_decode_bytes(stream_data,int(stream_type.get("next",0)))
   if !frame_type.get("ok",false)||int(frame_type.get("value",-1))!=4 {
      return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state}
   }
   def frame_length=quic.quic_varint_decode_bytes(stream_data,int(frame_type.get("next",0)))
   if !frame_length.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state} }
   def start=int(frame_length.get("next",0))
   def size=int(frame_length.get("value",-1))
   if size<0||start+size>stream_data.len { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state} }
   mut payload=[]
   mut i=start
   while i<start+size { payload=payload.append(int(stream_data[i])&255) i+=1 }
   def parsed=h3.h3_settings_parse(bytes_to_str(payload))
   if !parsed.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state} }
   def settings=parsed.get("settings",dict())
   def capacity=int(settings.get("1",0))
   def blocked=int(settings.get("7",0))
   if capacity<0||capacity>1073741823||blocked<0||blocked>1073741823 {
      return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state}
   }
   tls_state["peer_qpack_capacity"]=capacity
   tls_state["peer_qpack_blocked_streams"]=blocked
   tls_state["peer_settings_seen"]=true
   {"ok":true,"error":NET_OK,"tls_state":tls_state,"settings":settings,
      "peer_qpack_capacity":capacity,"peer_qpack_blocked_streams":blocked}
}

fn quic_h3_request_packets(dict tls_state,dict qpack_state,int stream_id,str method,
   str authority,str path,str body="",list headers=[]) dict {
   "Encode client SETTINGS, QPACK encoder instructions, and an HTTP/3 request into 1-RTT QUIC packets."
   if to_str(tls_state.get("stage",""))!="connected"||to_str(tls_state.get("alpn",""))!="h3"||
   stream_id<0||(stream_id&3)!=0 { return {"ok":false,"error":NET_EINVAL,"tls_state":tls_state,"qpack_state":qpack_state} }
   def app=tls_state.get("application_keys",dict())
   def secret=app.get("client_app_secret",[])
   if secret.len==0 { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state,"qpack_state":qpack_state} }
   def peer_qpack_capacity=int(tls_state.get("peer_qpack_capacity",0))
   def encoder_capacity=int(qpack_state.get("capacity",0))
   if peer_qpack_capacity<0||encoder_capacity<0||encoder_capacity>peer_qpack_capacity {
      return {"ok":false,"error":NET_EPROTO,"reason":"qpack_capacity_not_negotiated",
         "tls_state":tls_state,"qpack_state":qpack_state}
   }
   def suite=int(tls_state.get("suite",0))
   def keys=quic.quic_derive_packet_keys(suite,secret)
   if !keys.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state,"qpack_state":qpack_state} }
   def include_encoder=!tls_state.get("qpack_encoder_started",false)
   def encoded=h3.h3_encode_request_qpack(qpack_state,stream_id,method,authority,path,
      body,headers,include_encoder)
   if !encoded.get("ok",false) { return {"ok":false,"error":encoded.get("error",NET_EPROTO),"tls_state":tls_state,"qpack_state":qpack_state} }
   mut packets=[]
   mut pn=int(tls_state.get("application_packet_number",0))
   if !tls_state.get("h3_control_sent",false) {
      def local_capacity=int(tls_state.get("local_qpack_capacity",0))
      def local_blocked=int(tls_state.get("local_qpack_blocked_streams",0))
      def settings=_net_h3_bytes(h3.h3_settings_encode(local_capacity,65536,local_blocked))
      mut control=[0]
      control=_net_append_ints(control,settings)
      def sent_control=_net_quic_app_stream_packets(tls_state,keys,2,control,false,pn)
      if !sent_control.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state,"qpack_state":qpack_state} }
      mut control_packets=sent_control.get("packets",[])
      mut i=0
      while i<control_packets.len { packets=packets.append(control_packets[i]) i+=1 }
      pn=int(sent_control.get("next_packet_number",pn))
      tls_state["h3_control_sent"]=true
   }
   def encoder=_net_h3_bytes(to_str(encoded.get("encoder_stream","")))
   if encoder.len>0 {
      def sent_encoder=_net_quic_app_stream_packets(tls_state,keys,6,encoder,false,pn)
      if !sent_encoder.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state,"qpack_state":encoded.get("state",qpack_state)} }
      mut encoder_packets=sent_encoder.get("packets",[])
      mut i=0
      while i<encoder_packets.len { packets=packets.append(encoder_packets[i]) i+=1 }
      pn=int(sent_encoder.get("next_packet_number",pn))
      tls_state["qpack_encoder_started"]=true
   }
   def request=_net_h3_bytes(to_str(encoded.get("request","")))
   def sent_request=_net_quic_app_stream_packets(tls_state,keys,stream_id,request,true,pn)
   if !sent_request.get("ok",false) { return {"ok":false,"error":NET_EPROTO,"tls_state":tls_state,"qpack_state":encoded.get("state",qpack_state)} }
   mut request_packets=sent_request.get("packets",[])
   mut i=0
   while i<request_packets.len { packets=packets.append(request_packets[i]) i+=1 }
   tls_state["application_packet_number"]=sent_request.get("next_packet_number",pn)
   {"ok":true,"packets":packets,"tls_state":tls_state,
      "qpack_state":encoded.get("state",qpack_state),"stream_id":stream_id}
}

fn ssh_parse_identification(str line) dict { return ssh.ssh_parse_identification(line) }

fn ssh_parse_packet(str packet, int block_size=8) dict { return ssh.ssh_parse_packet(packet, block_size) }

fn ssh_parse_kexinit(str payload) dict { return ssh.ssh_parse_kexinit(payload) }

fn ssh_mpint(list little_endian) list<int> { return ssh.ssh_mpint(little_endian) }

fn ssh_curve25519_shared(list private_key, list peer_public) list<int> { return ssh.ssh_curve25519_shared(private_key, peer_public) }

fn ssh_curve25519_exchange_hash(str client_version, str server_version, list client_kexinit, list server_kexinit, str server_host_key, list client_ephemeral, list server_ephemeral, list shared_secret) list<int> { return ssh.ssh_curve25519_exchange_hash(client_version, server_version, client_kexinit, server_kexinit, server_host_key, client_ephemeral, server_ephemeral, shared_secret) }

fn ssh_kdf_sha256(list k_mpint, list exchange_hash, list session_id, int letter, int out_len) list<int> { return ssh.ssh_kdf_sha256(k_mpint, exchange_hash, session_id, letter, out_len) }

fn ssh_gcm_encrypt_packet(list key, list iv, int sequence, list payload) list<int> { return ssh.ssh_gcm_encrypt_packet(key, iv, sequence, payload) }

fn ssh_gcm_decrypt_packet(list key, list iv, int sequence, list packet) dict { return ssh.ssh_gcm_decrypt_packet(key, iv, sequence, packet) }

fn ssh_ed25519_fingerprint(str host_key_blob) str { return ssh.ssh_ed25519_fingerprint(host_key_blob) }

fn ssh_verify_ed25519_host_signature(str host_key_blob, str signature_blob, list message) bool { return ssh.ssh_verify_ed25519_host_signature(host_key_blob, signature_blob, message) }

fn ssh_verify_ed25519_host_pin(str host_key_blob, str expected_fingerprint) bool { return ssh.ssh_verify_ed25519_host_pin(host_key_blob, expected_fingerprint) }

fn ssh_connect(str host, str user, str password, str expected_fingerprint, int port=22, int timeout_ms=10000) dict { return ssh.ssh_connect(host, user, password, expected_fingerprint, port, timeout_ms) }

fn ssh_handshake(str host, str expected_fingerprint, int port=22, int timeout_ms=10000) dict { return ssh.ssh_handshake(host, expected_fingerprint, port, timeout_ms) }

fn ssh_send(dict session, list payload) dict { return ssh.ssh_send(session, payload) }

fn ssh_receive(dict session) dict { return ssh.ssh_receive(session) }

fn ssh_close(dict session) dict { return ssh.ssh_close(session) }

fn ssh_channel_open_session(dict session, int channel_id=0, int window=2097152, int max_packet=32768) dict { return ssh.ssh_channel_open_session(session, channel_id, window, max_packet) }

fn ssh_channel_request(dict session, str request, bool want_reply=true, list request_data=[]) dict { return ssh.ssh_channel_request(session, request, want_reply, request_data) }

fn ssh_channel_write(dict session, list data) dict { return ssh.ssh_channel_write(session, data) }

fn ssh_channel_read(dict session, int max_bytes=32768) dict { return ssh.ssh_channel_read(session, max_bytes) }

fn ssh_channel_close(dict session) dict { return ssh.ssh_channel_close(session) }

fn sftp_parse_packet(str packet) dict { return sftp.sftp_parse_packet(packet) }

fn sftp_init_packet(int version=3) str { return sftp.sftp_init_packet(version) }

fn sftp_request_packet(int typ, int request_id, str body="") str { return sftp.sftp_request_packet(typ, request_id, body) }

fn sftp_open_request(int request_id, str path, int flags=1) str { return sftp.sftp_open_request(request_id, path, flags) }

fn sftp_read_request(int request_id, str handle, int offset, int length) str { return sftp.sftp_read_request(request_id, handle, offset, length) }

fn sftp_write_request(int request_id, str handle, int offset, str data) str { return sftp.sftp_write_request(request_id, handle, offset, data) }

fn sftp_close_request(int request_id, str handle) str { return sftp.sftp_close_request(request_id, handle) }

fn sftp_parse_status(dict packet) dict { return sftp.sftp_parse_status(packet) }

fn sftp_parse_handle(dict packet) dict { return sftp.sftp_parse_handle(packet) }

fn sftp_parse_data(dict packet) dict { return sftp.sftp_parse_data(packet) }

fn sftp_string(str value) str { return sftp.sftp_string(value) }

fn sftp_start(dict session) dict { return sftp.sftp_start(session) }

fn sftp_client_open(dict session, str path, int flags=1) dict { return sftp.sftp_client_open(session, path, flags) }

fn sftp_client_read(dict session, str handle, int offset, int length=32768) dict { return sftp.sftp_client_read(session, handle, offset, length) }

fn sftp_client_write(dict session, str handle, int offset, str data) dict { return sftp.sftp_client_write(session, handle, offset, data) }

fn sftp_client_close(dict session, str handle) dict { return sftp.sftp_client_close(session, handle) }

fn sftp_download_file(dict session, str path, int max_bytes=67108864) dict { return sftp.sftp_download_file(session, path, max_bytes) }

fn sftp_upload_file(dict session, str path, str data) dict { return sftp.sftp_upload_file(session, path, data) }

fn sftp_shutdown(dict session) dict { return sftp.sftp_shutdown(session) }

fn requests_get(str url) { return req.requests_get(url) }

fn requests_get_host(str host, int port, str path="/") { return req.requests_get_host(host, port, path) }

fn request(any method, any url=0, any data=0, any headers=0, any options=0) { return req.request(method, url, data, headers, options) }

fn request_raw(any method, any url=0, any data=0, any headers=0, any options=0) { return req.request_raw(method, url, data, headers, options) }

fn prepare_request(any method, any url=0, any data=0, any headers=0, any options=0) { return req.prepare_request(method, url, data, headers, options) }

fn requests_prepare(any method, any url=0, any data=0, any headers=0, any options=0) { return req.requests_prepare(method, url, data, headers, options) }

fn requests_get_parsed(str url, any headers=0, any options=0) { return req.requests_get_parsed(url, headers, options) }

fn requests_get_host_parsed(str host, int port, str path="/", any headers=0) { return req.requests_get_host_parsed(host, port, path, headers) }

fn requests_post(str url, any data="", any headers=0, any options=0) { return req.requests_post(url, data, headers, options) }

fn requests_put(str url, any data="", any headers=0, any options=0) { return req.requests_put(url, data, headers, options) }

fn requests_delete(str url, any headers=0, any options=0) { return req.requests_delete(url, headers, options) }

fn requests_post_raw(str url, any data="", any headers=0, any options=0) { return req.requests_post_raw(url, data, headers, options) }

fn requests_put_raw(str url, any data="", any headers=0, any options=0) { return req.requests_put_raw(url, data, headers, options) }

fn requests_delete_raw(str url, any headers=0, any options=0) { return req.requests_delete_raw(url, headers, options) }

fn requests_request(any method, any url=0, any data=0, any headers=0, any options=0) { return req.requests_request(method, url, data, headers, options) }

fn requests_request_raw(any method, any url=0, any data=0, any headers=0, any options=0) { return req.requests_request_raw(method, url, data, headers, options) }

fn requests(any url, any method="GET", any data=0, any headers=0, bool parsed=true, any options=0) { return req.requests(url, method, data, headers, parsed, options) }

fn requests_parse_url(str url) { return req.requests_parse_url(url) }

fn requests_parse_url_ex(str url) { return req.requests_parse_url_ex(url) }

fn requests_parse_query(str q) { return req.requests_parse_query(q) }

fn requests_parse_response(str raw) { return req.requests_parse_response(raw) }

fn fetch_available() bool { return fetch.fetch_available() }

fn fetch_request(str method, str url, any data=0, any headers=0, int timeout_sec=60, str user_agent="nytrix/1.0", any options=0) any {
   "Runs the fetch request operation."
   return fetch.fetch_request(method, url, data, headers, timeout_sec, user_agent, options)
}

fn fetch_request_raw(str method, str url, any data=0, any headers=0, int timeout_sec=60, str user_agent="nytrix/1.0", any options=0) str {
   "Runs the fetch request raw operation."
   return fetch.fetch_request_raw(method, url, data, headers, timeout_sec, user_agent, options)
}

fn fetch_get(str url, any headers=0, int timeout_sec=60, str user_agent="nytrix/1.0", any options=0) any {
   "Runs the fetch get operation."
   return fetch.fetch_get(url, headers, timeout_sec, user_agent, options)
}

fn fetch_body(str url, int timeout_sec=60, str user_agent="nytrix/1.0") any {
   "Runs the fetch fetch operation."
   return fetch.fetch_body(url, timeout_sec, user_agent)
}

#main {
   assert(htons(80) == 20480 && ipv4_parse("127.0.0.1") == gethostbyname("localhost"), "net socket wrappers")
   def url = http_parse_url("http://example.com:8080/a?b=c")
   def req_url = requests_parse_url("https://example.com/x")
   assert(url.get(0) == "example.com" && url.get(1) == 8080 && url.get(2) == "/a?b=c", "net http facade")
   assert(req_url.get(0) == "example.com" && req_url.get(1) == 443 && req_url.get(2) == "/x", "net requests facade")
   def query = http_parse_query("a=1&b=two")
   assert(query.get("a") == "1" && query.get("b") == "two" && is_bool(fetch_available()), "net parse/fetch facade")
   print("✓ core.os.net self-test passed")
}
