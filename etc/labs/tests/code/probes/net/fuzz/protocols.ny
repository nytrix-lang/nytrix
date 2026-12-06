;; Deterministic mutation tests for native network protocol parsers.
;; Every target receives every seed and each of the 10,000 mutations.
use core
use core.math.random (seed, rand)
use core.math.bin (bytes_to_str)
use core.os.net.h1 (h1_parse_response_head, h1_chunked_new, h1_chunked_feed)
use core.os.net.ftp (ftp_parse_reply)
use core.os.net.gopher (gopher_parse_menu)
use core.os.net.tftp (tftp_parse_packet)
use core.os.net.mqtt (mqtt_parse_packet)
use core.os.net.ws (ws_parse_frame)
use core.os.net.smtp (smtp_parse_reply)
use core.os.net.imap (imap_parse_line)
use core.os.net.pop3 (pop3_parse_status)
use core.os.net.dict (dict_parse_reply)
use core.os.net.ldap (ldap_parse_message, ldap_ber_tlv, ldap_filter_encode)
use core.os.net.quic (quic_varint_decode, h3_parse_frame, quic_parse_header)
use core.os.net.ssh (ssh_parse_identification, ssh_parse_packet)
use core.os.net.sftp (sftp_parse_packet, sftp_open_request, sftp_read_request, sftp_write_request, sftp_close_request)
use core.os.net.h3 (h3_parse_frame, h3_settings_parse, h3_settings_encode)

fn _fuzz_bytes(str s) bytes {
   def b=bytes(s.len)
   mut i=0
   while i<s.len { b=bytes_set(b,i,load8(s,i)&255) i+=1 }
   b
}

fn _fuzz_text(any b) str {
   mut out=[]
   mut i=0
   while i<b.len { out=out.append(int(b.get(i,0))&255) i+=1 }
   bytes_to_str(out)
}

fn _fuzz_target(str s) int {
   _=h1_parse_response_head(s)
   _=h1_chunked_feed(h1_chunked_new(65536),s,true)
   _=ftp_parse_reply(s)
   _=gopher_parse_menu(s,256)
   _=tftp_parse_packet(s)
   _=mqtt_parse_packet(s)
   _=ws_parse_frame(s,true,65536)
   _=smtp_parse_reply(s)
   _=imap_parse_line(s)
   _=pop3_parse_status(s)
   _=dict_parse_reply(s)
   _=ldap_parse_message(s)
   _=ldap_ber_tlv(s)
   _=ldap_filter_encode(s)
   _=quic_varint_decode(s)
   _=h3_parse_frame(s,0,65536)
   _=quic_parse_header(s)
   _=ssh_parse_identification(s)
   _=ssh_parse_packet(s)
   _=sftp_parse_packet(s)
   _=sftp_parse_packet(sftp_open_request(1,s,3))
   _=sftp_parse_packet(sftp_read_request(2,"fuzz",0,4096))
   _=sftp_parse_packet(sftp_write_request(3,"fuzz",0,s))
   _=sftp_parse_packet(sftp_close_request(4,"fuzz"))
   _=h3_parse_frame(s,0,65536)
   _=h3_settings_parse(s)
   0
}

#main {
   def seeds=[
      "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n",
      "4\r\ntest\r\n0\r\n\r\n",
      "220-welcome\r\n220 ready\r\n",
      "0Readme\t/readme\texample.org\t70\r\n.\r\n",
      bytes_to_str([0,4,0,1]),
      bytes_to_str([0xd0,0]),
      "250-example\r\n250 ready\r\n",
      "* OK ready",
      "+OK ready",
      "220 dict ready\r\n",
      bytes_to_str([0x30,0x03,0x02,0x01,0x01]),
      bytes_to_str([0x40]),
      "SSH-2.0-Nytrix_1.0\r\n",
      bytes_to_str([0,0,0,5,1,0,0,0,3]),
      h3_settings_encode(),
      "(&(uid=alice)(mail=*))",
      "(|(cn=Al*ce)(sn:dn:caseExactMatch:=Smith))",
      "(!(uid=blocked))"
   ]
   seed(0x4d345f4e)
   mut runs=0
   mut i=0
   while i<seeds.len {
      mut one=""
      if is_str(seeds.get(i)) { one=seeds.get(i) }
      _=_fuzz_target(one)
      runs+=1
      i+=1
   }
   i=0
   while i<10000 {
      mut base=""
      if is_str(seeds.get(i%seeds.len)) { base=seeds.get(i%seeds.len) }
      mut m=_fuzz_bytes(base)
      if m.len>0 {
         def pos=int(rand())%m.len
         m=bytes_set(m,pos,(load8(m,pos)&255)^(int(rand())&255))
      }
      _=_fuzz_target(_fuzz_text(m))
      runs+=1
      i+=1
   }
   print("Network parser mutation sweep completed "+to_str(runs)+" executions per target")
}
