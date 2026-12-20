;; Deterministic in-process X.509 parser mutator; ny-fuzz itself targets C.
use core
use core.os
use core.os.net.x509 (x509_parse_der,x509_match_host,x509_pem_certificates)
use core.math.random (seed,rand)
use core.math.bin (str_to_bytes)

fn dup_bytes(any src) bytes {
   def b=bytes(src.len)
   mut i=0
   while i<src.len {
      def value=(is_str(src) || is_bytes(src)) ? load8(src,i) : int(src[i])
      b=bytes_set(b,i,value & 255)
      i+=1
   }
   b
}

fn fuzz_target(any input) int {
   if !(is_bytes(input) || is_list(input) || is_str(input)) { return 0 }
   def cert=x509_parse_der(input)
   if cert["ok"] { _=x509_match_host(cert,"example.com") }
   0
}

#main {
   def pem=unwrap(file_read("etc/assets/dict/corpus/net/x509_valid.pem"))
   def certs=x509_pem_certificates(pem)
   mut corpus=[]
   if certs.len>0 { corpus=corpus.append(dup_bytes(certs.get(0))) }
   def env_seed=env("FUZZ_SEED_FILE")
   if is_str(env_seed) && env_seed.len>0 {
      def txt=file_read(to_str(env_seed))
      match txt {
         ok(s) -> { if s.len>0 { corpus=corpus.append(str_to_bytes(s)) } }
         err(ignore) -> { ignore }
      }
   }
   if corpus.len==0 { panic("no X.509 seed loaded") }
   seed(0x584e3530)
   mut runs=0
   mut i=0
   while i<corpus.len {
      fuzz_target(corpus.get(i))
      i+=1
      runs+=1
   }
   def base=corpus.get(0)
   mut iter=0
   while iter<10000 {
      mut m=dup_bytes(base)
      def mode=int(rand())%4
      if mode==0 && m.len>0 {
         def pos=int(rand())%m.len
         m=bytes_set(m,pos,(int(m.get(pos,0)) & 255) ^ (int(rand()) & 255))
      } elif mode==1 && m.len>4 {
         def pos2=int(rand())%m.len
         m=bytes_set(m,pos2,int(rand()) & 255)
      } elif mode==2 && m.len>0 {
         def n=int(rand())%m.len
         def cut=bytes(n)
         mut j=0
         while j<n {
            cut=bytes_set(cut,j,int(m.get(j,0)) & 255)
            j+=1
         }
         m=cut
      } elif m.len>1 {
         def pos3=int(rand())%(m.len-1)
         m=bytes_set(m,pos3,int(m.get(pos3+1,0)) & 255)
      }
      fuzz_target(m)
      runs+=1
      iter+=1
   }
   print("fuzz_x509 completed " + to_str(runs) + " executions")
}
