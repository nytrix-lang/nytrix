;; Deterministic builtin C fixtures for every ny-fuzz gen profile.
module core.comp.fuzz.fixtures(varargs_case, integer_case, struct_case, bits_case,
   atomic_case, alias_case, gnu_case, atomic_supported_case, summary, repro, promotion)
use core
use core.str (hex_val, join, Builder, builder_append, builder_to_str, builder_free, atoi)

fn _words(str seed) list {
   if seed.len != 16 { return [] }
   mut list<int> words = []
   for i in [12,8,4,0] {
      mut int word = 0
      for j in range(4) {
         def digit = hex_val(load8(seed,i+j))
         if digit < 0 || digit > 15 { return [] }
         word = 16*word+digit
      }
      words = words.append(word)
   }
   words
}

fn _rng_state(list words, list mult, int add) list {
   mut state = _mul(words,mult)
   mut int carry = add
   for i in range(4) {
      carry += state[i]
      state[i] = carry & 65535
      carry = carry >> 16
   }
   state
}

fn _header(ptr out, bool varargs) ptr {
   if varargs { out = builder_append(out, "#include <stdarg.h>\n") }
   out = builder_append(out, "#include <stdint.h>\n#include <stdio.h>\n")
   out = builder_append(out, "static uint64_t sink = 1469598103934665603ull;\n")
   builder_append(out, "static void mix(uint64_t v) { sink = (sink ^ v) * 1099511628211ull; }\n")
}

fn _epilogue(ptr out) ptr {
   builder_append(out, "  printf(\"%llu\\n\", (unsigned long long)sink);\n  return 0;\n}\n")
}

;; SplitMix64 in base 65536, low word first. All intermediate sums fit in
;; an ordinary Ny integer, including seeds with the high bit set.
fn _mul(list<int> a, list<int> b) list<int> {
   mut list<int> out = []
   mut int carry = 0
   for i in range(4) {
      for j in range(i+1) { carry += a[j]*b[i-j] }
      out = out.append(carry & 65535)
      carry = carry >> 16
   }
   out
}

fn _mix(list<int> x, int shift) list<int> {
   def int lo = x[0]+(x[1]<<16)
   def int hi = x[2]+(x[3]<<16)
   def int a = lo ^ (lo>>shift) ^ ((hi<<(32-shift)) & 0xffffffff)
   def int b = hi ^ (hi>>shift)
   [a & 65535,a>>16,b & 65535,b>>16]
}

fn _draw(list<int> state, int bound) int {
   def step = [0x7c15,0x7f4a,0x79b9,0x9e37]
   mut int carry = 0
   for i in range(4) {
      carry += state[i]+step[i]
      state[i] = carry & 65535
      carry = carry >> 16
   }
   def z = _mul(_mix(state,30),[0xe5b9,0x1ce4,0x476d,0xbf58])
   def y = _mul(_mix(z,27),[0x11eb,0x1331,0x49bb,0x94d0])
   def x = _mix(y,31)
   mut int r = 0
   for i in [3,2,1,0] { r = (r*65536+x[i])%bound }
   r
}

fn varargs_case(str seed) str {
   "Render one deterministic fixture from a 16-digit unsigned hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0x642f,0x78bd,0x1d64,0xa076],13)
   mut lines = ["""#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
static uint64_t sink = 1469598103934665603ull;
static void mix(uint64_t v) { sink = (sink ^ v) * 1099511628211ull; }
static __attribute__((noinline)) uint64_t vmix(const char *fmt, ...) {
  va_list ap;
  uint64_t acc = 7;
  va_start(ap, fmt);
  for (; *fmt; ++fmt) {
    switch (*fmt) {
    case 'i': acc = acc * 31 + (uint64_t)(uint32_t)va_arg(ap, int); break;
    case 'l': acc = acc * 31 + (uint64_t)va_arg(ap, long long); break;
    case 'u': acc = acc * 31 + (uint64_t)va_arg(ap, unsigned); break;
    case 'd': acc = acc * 31 + (uint64_t)(uint32_t)va_arg(ap, double); break;
    }
  }
  va_end(ap);
  return acc;
}
int main(void) {"""]
   def kinds = ["i","l","u","d","i"]
   def calls = 4+_draw(state,6)
   for call in range(calls) {
      def n = 1+_draw(state,12)
      mut fmt = ""
      for i in range(n) { fmt += kinds[_draw(state,5)] }
      mut line = "  mix(vmix(\""+fmt+"\""
      for i in range(n) {
         def v = _draw(state,16777216)
         def c = load8(fmt,i)
         line += ", "
         if c == 105 { line += to_str(v-1048576) }
         elif c == 108 { line += to_str((v<<20)|v)+"LL" }
         elif c == 117 { line += to_str(v)+"u" }
         else { line += to_str(v)+".0" }
      }
      lines = lines.append(line+"));")
   }
   join(lines,"\n")+"\n  printf(\"%llu\\n\", (unsigned long long)sink);\n  return 0;\n}\n"
}

fn _types() list {
   ["uint8_t","int8_t","uint16_t","int16_t","uint32_t","int32_t","uint64_t","int64_t"]
}

fn _pick_type(list state) str {
   _types()[_draw(state,8)]
}

fn _atom(list state, list vars, bool in_loop) str {
   if vars.len > 0 && _draw(state,10) < 7 {
      return vars[_draw(state,vars.len)]
   }
   if in_loop && _draw(state,10) < 3 { return "(uint64_t)i" }
   def widths = [4,8,16,31]
   def bits = widths[_draw(state,4)]
   to_str(_draw(state,1<<bits))+"u"
}

fn _emit_temp(ptr out, list ctx, str body) str {
   ctx[0] = ctx[0]+1
   def name = "e"+to_str(ctx[0])
   out = builder_append(out,"  uint64_t "+name+" = "+body+";\n")
   name
}

fn _expr(ptr out, list state, list vars, list ctx, int depth, bool in_loop) str {
   if depth == 0 { return _atom(state,vars,in_loop) }
   def k = _draw(state,11)
   def a = _expr(out,state,vars,ctx,depth-1,in_loop)
   def b = _expr(out,state,vars,ctx,depth-1,in_loop)
   if k == 0 { return _emit_temp(out,ctx,"(uint64_t)("+a+") + (uint64_t)("+b+")") }
   if k == 1 { return _emit_temp(out,ctx,"(uint64_t)("+a+") - (uint64_t)("+b+")") }
   if k == 2 { return _emit_temp(out,ctx,"(uint64_t)("+a+") * (uint64_t)("+b+")") }
   if k == 3 { return _emit_temp(out,ctx,"(uint64_t)("+a+") & (uint64_t)("+b+")") }
   if k == 4 { return _emit_temp(out,ctx,"(uint64_t)("+a+") | (uint64_t)("+b+")") }
   if k == 5 { return _emit_temp(out,ctx,"(uint64_t)("+a+") ^ (uint64_t)("+b+")") }
   if k == 6 { return _emit_temp(out,ctx,"(uint64_t)("+a+") << ("+b+" & 63u)") }
   if k == 7 { return _emit_temp(out,ctx,"(uint64_t)("+a+") >> ("+b+" & 63u)") }
   if k == 8 {
      def ty = _pick_type(state)
      return _emit_temp(out,ctx,"(uint64_t)("+ty+")("+a+")")
   }
   if k == 9 {
      def cmps = ["<","<=","==","!=",">",">="]
      def cmp = cmps[_draw(state,6)]
      def ty = _pick_type(state)
      def x = _expr(out,state,vars,ctx,depth-1,in_loop)
      def y = _expr(out,state,vars,ctx,depth-1,in_loop)
      return _emit_temp(out,ctx,"("+ty+")("+a+") "+cmp+" ("+ty+")("+b+") ? (uint64_t)("+x+") : (uint64_t)("+y+")")
   }
   def op = _draw(state,2) != 0 ? "%" : "/"
   _emit_temp(out,ctx,"(uint64_t)("+a+") "+op+" ((uint64_t)("+b+") | 1u)")
}

fn integer_case(str seed, bool small=false) str {
   "Render one deterministic integer-program fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0xdd1d,0x4f6c,0xf491,0x2545],1)
   mut ptr out = Builder(4096)
   out = _header(out,false)
   def nglobals = 3+_draw(state,5)
   mut list global_type = []
   mut list globals = []
   for i in range(nglobals) {
      def ty = _pick_type(state)
      global_type = global_type.append(ty)
      out = builder_append(out,"static "+ty+" g"+to_str(i)+" = "+to_str(_draw(state,1<<31))+";\n")
      globals = globals.append("g"+to_str(i))
   }
   def nfun = small ? 1 : 2+_draw(state,3)
   mut list protos = []
   mut list nparams = []
   mut list ptypes = []
   for f in range(nfun) {
      mut ptr body = Builder(2048)
      def ctx = [f*1000]
      mut list vars = []
      for name in globals { vars = vars.append(name) }
      def np = 1+_draw(state,3)
      nparams = nparams.append(np)
      mut proto = ""
      mut list types = []
      for p in range(np) {
         def ty = _pick_type(state)
         types = types.append(ty)
         proto += (p > 0 ? ", " : "")+ty+" a"+to_str(p)
         vars = vars.append("a"+to_str(p))
      }
      protos = protos.append(proto)
      ptypes = ptypes.append(types)
      def ntemps = small ? 1 : 2+_draw(state,4)
      mut last = ""
      for k in range(ntemps) {
         def depth = small ? 1+_draw(state,2) : 1+_draw(state,3)
         def v = _expr(body,state,vars,ctx,depth,false)
         last = "t"+to_str(k)
         body = builder_append(body,"  "+_pick_type(state)+" "+last+" = (uint64_t)("+v+");\n")
         vars = vars.append(last)
      }
      if !small && _draw(state,10) < 6 {
         mut ptr inner = Builder(512)
         def v = _expr(inner,state,vars,ctx,2,true)
         def count = 2+_draw(state,5)
         def inner_text = builder_to_str(inner)
         builder_free(inner)
         body = builder_append(body,"  for (int i = 0; i < "+to_str(count)+"; ++i) {\n"+inner_text+
            "    "+last+" = (uint64_t)("+v+");\n  }\n")
      }
      if !small {
         def v = _expr(body,state,vars,ctx,2,false)
         def gidx = _draw(state,nglobals)
         body = builder_append(body,"  g"+to_str(gidx)+" = ("+global_type[0]+")("+v+");\n")
      }
      def ret = _expr(body,state,vars,ctx,small ? 1 : 3,false)
      body = builder_append(body,"  return (uint64_t)("+ret+");\n")
      def body_text = builder_to_str(body)
      builder_free(body)
      out = builder_append(out,"static __attribute__((noinline)) uint64_t f"+to_str(f)+"("+
         protos[f]+") {\n"+body_text+"}\n")
   }
   out = builder_append(out,"int main(void) {\n")
   def calls = small ? 2 : 4+_draw(state,8)
   def bit_choices = [6,20,31]
   for c in range(calls) {
      def f = _draw(state,nfun)
      mut line = "  mix(f"+to_str(f)+"("
      for p in range(nparams[f]) {
         def ty = ptypes[f][p]
         def bits = bit_choices[_draw(state,3)]
         def value = _draw(state,1<<bits)
         line += (p > 0 ? ", " : "")+"("+ty+")"+to_str(value)+"u"
      }
      out = builder_append(out,line+"));\n")
   }
   for i in range(nglobals) {
      out = builder_append(out,"  mix((uint64_t)g"+to_str(i)+");\n")
   }
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn _binop_k(list state) str {
   ["+","-","*","^","|","&"][_draw(state,6)]
}

fn struct_case(str seed) str {
   "Render one deterministic struct-program fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0x7c15,0x7f4a,0x79b9,0x9e37],7)
   mut ptr out = Builder(4096)
   out = _header(out,true)
   def nf = 3+_draw(state,4)
   mut list ft = []
   out = builder_append(out,"struct S {\n")
   for i in range(nf) {
      def ty = _pick_type(state)
      ft = ft.append(ty)
      out = builder_append(out,"  "+ty+" f"+to_str(i)+";\n")
   }
   out = builder_append(out,"};\n")
   def nfun = 2+_draw(state,3)
   mut list pointer_form = []
   for f in range(nfun) {
      def by_pointer = _draw(state,3) == 0
      pointer_form = pointer_form.append(by_pointer)
      if by_pointer {
         out = builder_append(out,"static __attribute__((noinline)) void u"+to_str(f)+
            "(struct S *s, uint64_t k) {\n")
      } else {
         out = builder_append(out,"static __attribute__((noinline)) struct S u"+to_str(f)+
            "(struct S s, uint64_t k) {\n")
      }
      def sel = by_pointer ? "s->" : "s."
      def stmts = 2+_draw(state,4)
      for k in range(stmts) {
         def a = _draw(state,nf)
         def b = _draw(state,nf)
         def op = _binop_k(state)
         if _draw(state,4) == 0 {
            out = builder_append(out,"  "+sel+"f"+to_str(a)+" = ("+ft[a]+")((uint64_t)"+sel+
               "f"+to_str(a)+" >> ((uint64_t)"+sel+"f"+to_str(b)+" & 31u));\n")
         } else {
            out = builder_append(out,"  "+sel+"f"+to_str(a)+" = ("+ft[a]+")((uint64_t)"+sel+
               "f"+to_str(a)+" "+op+" ((uint64_t)"+sel+"f"+to_str(b)+" "+_binop_k(state)+" k));\n")
         }
      }
      if !by_pointer { out = builder_append(out,"  return s;\n") }
      out = builder_append(out,"}\n")
   }
   out = builder_append(out,"static void mix_struct(struct S s) {\n")
   for i in range(nf) {
      out = builder_append(out,"  mix((uint64_t)s.f"+to_str(i)+");\n")
   }
   out = builder_append(out,"}\nint main(void) {\n  struct S a[3];\n")
   for e in range(3) {
      mut line = "  a["+to_str(e)+"] = (struct S){"
      for i in range(nf) {
         line += (i > 0 ? ", " : "")+"("+ft[i]+")"+to_str(_draw(state,1<<30))+"u"
      }
      out = builder_append(out,line+"};\n")
   }
   def calls = 4+_draw(state,6)
   for c in range(calls) {
      def f = _draw(state,nfun)
      def dst = _draw(state,3)
      def src = _draw(state,3)
      out = builder_append(out,"  a["+to_str(dst)+"] = a["+to_str(src)+"];\n")
      if pointer_form[f] {
         out = builder_append(out,"  u"+to_str(f)+"(&a["+to_str(dst)+"], "+
            to_str(_draw(state,1<<20))+"u);\n")
      } else {
         out = builder_append(out,"  a["+to_str(dst)+"] = u"+to_str(f)+"(a["+to_str(dst)+"], "+
            to_str(_draw(state,1<<20))+"u);\n")
      }
   }
   for e in range(3) {
      out = builder_append(out,"  mix_struct(a["+to_str(e)+"]);\n")
   }
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn bits_case(str seed) str {
   "Render one deterministic bit-field fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0xed03,0xd192,0x4a32,0xd1b5],11)
   mut ptr out = Builder(4096)
   out = _header(out,true)
   def nf = 3+_draw(state,5)
   out = builder_append(out,"struct B {\n")
   for i in range(nf) {
      def width = 1+_draw(state,31)
      out = builder_append(out,"  unsigned f"+to_str(i)+" : "+to_str(width)+";\n")
   }
   out = builder_append(out,"  uint64_t tail;\n};\n")
   def nfun = 2+_draw(state,3)
   for f in range(nfun) {
      out = builder_append(out,"static __attribute__((noinline)) struct B u"+to_str(f)+
         "(struct B b, unsigned k) {\n")
      def stmts = 2+_draw(state,5)
      for k in range(stmts) {
         def a = _draw(state,nf)
         def c = _draw(state,nf)
         def action = _draw(state,4)
         if action == 0 {
            def op = _binop_k(state)
            out = builder_append(out,"  b.f"+to_str(a)+" = b.f"+to_str(c)+" "+op+" k;\n")
         } elif action == 1 {
            out = builder_append(out,"  b.f"+to_str(a)+" += b.f"+to_str(c)+";\n")
         } elif action == 2 {
            out = builder_append(out,"  b.f"+to_str(a)+" = (unsigned)((uint64_t)b.f"+to_str(c)+
               " << (k & 7u));\n")
         } else {
            out = builder_append(out,"  b.tail += (uint64_t)b.f"+to_str(a)+" * (b.f"+to_str(c)+
               " + 1u);\n")
         }
      }
      out = builder_append(out,"  return b;\n}\n")
   }
   out = builder_append(out,"static void mix_bits(struct B b) {\n")
   for i in range(nf) {
      out = builder_append(out,"  mix((uint64_t)b.f"+to_str(i)+");\n")
   }
   out = builder_append(out,"  mix(b.tail);\n}\nint main(void) {\n  struct B b = {0};\n")
   for i in range(nf) {
      out = builder_append(out,"  b.f"+to_str(i)+" = "+to_str(_draw(state,1<<30))+"u;\n")
   }
   def calls = 3+_draw(state,6)
   for c in range(calls) {
      def ufn = _draw(state,nfun)
      def arg = _draw(state,1<<20)
      out = builder_append(out,"  b = u"+to_str(ufn)+"(b, "+to_str(arg)+"u);\n  mix_bits(b);\n")
   }
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn atomic_case(str seed) str {
   "Render one deterministic atomic-builtin fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0x28db,0xa0b4,0x7ed1,0xe703],17)
   mut ptr out = Builder(4096)
   out = _header(out,true)
   def types = ["uint8_t","uint16_t","uint32_t","uint64_t"]
   def n = 3+_draw(state,4)
   for i in range(n) {
      def ty = types[_draw(state,4)]
      def value = _draw(state,1<<20)
      out = builder_append(out,"static "+ty+" a"+to_str(i)+" = "+to_str(value)+"u;\n")
   }
   out = builder_append(out,"static __attribute__((noinline)) void step(unsigned k) {\n")
   def stmts = 5+_draw(state,8)
   for i in range(stmts) {
      def v = _draw(state,n)
      def w = _draw(state,n)
      def action = _draw(state,8)
      if action == 0 {
         out = builder_append(out,"  mix(__atomic_fetch_add(&a"+to_str(v)+", k, __ATOMIC_SEQ_CST));\n")
      } elif action == 1 {
         out = builder_append(out,"  mix(__atomic_fetch_sub(&a"+to_str(v)+", k + 3, __ATOMIC_SEQ_CST));\n")
      } elif action == 2 {
         out = builder_append(out,"  mix(__atomic_fetch_xor(&a"+to_str(v)+", k | 1, __ATOMIC_RELAXED));\n")
      } elif action == 3 {
         out = builder_append(out,"  mix(__atomic_fetch_and(&a"+to_str(v)+", ~(k & 7), __ATOMIC_ACQ_REL));\n")
      } elif action == 4 {
         out = builder_append(out,"  mix(__atomic_exchange_n(&a"+to_str(v)+", a"+to_str(w)+
            " + k, __ATOMIC_SEQ_CST));\n")
      } elif action == 5 {
         def av = "a"+to_str(v)
         out = builder_append(out,"  { __typeof__("+av+") e = "+av+
            "; mix(__atomic_compare_exchange_n(&"+av+", &e, e + k, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)); mix(e); }\n")
      } elif action == 6 {
         out = builder_append(out,"  __atomic_store_n(&a"+to_str(v)+", __atomic_load_n(&a"+to_str(w)+
            ", __ATOMIC_SEQ_CST) ^ k, __ATOMIC_SEQ_CST);\n")
      } else {
         out = builder_append(out,"  mix(__atomic_fetch_or(&a"+to_str(v)+", k << 1, __ATOMIC_SEQ_CST));\n")
      }
   }
   out = builder_append(out,"}\nint main(void) {\n")
   def calls = 3+_draw(state,5)
   for c in range(calls) {
      out = builder_append(out,"  step("+to_str(_draw(state,1<<16))+"u);\n")
   }
   for i in range(n) {
      out = builder_append(out,"  mix((uint64_t)a"+to_str(i)+");\n")
   }
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn alias_case(str seed) str {
   "Render one deterministic aliasing fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0xc6e3,0x9c88,0x6af0,0x8ebc],19)
   mut ptr out = Builder(4096)
   out = _header(out,true)
   out = builder_append(out,"#include <string.h>\n")
   out = builder_append(out,"union U { uint64_t q; uint32_t w[2]; uint16_t h[4]; uint8_t b[8]; };\n")
   out = builder_append(out,"static uint64_t buf[8];\n")
   out = builder_append(out,"static __attribute__((noinline)) void poke(unsigned k) {\n")
   out = builder_append(out,"  unsigned char *p = (unsigned char *)buf;\n  union U u;\n  uint32_t t;\n")
   def stmts = 5+_draw(state,8)
   for i in range(stmts) {
      def a = _draw(state,64)
      def b = _draw(state,8)
      def action = _draw(state,6)
      if action == 0 {
         def raw = a*5+3
         def target = raw%64 == 0 ? 1 : raw%64
         out = builder_append(out,"  p["+to_str(a)+"] = (unsigned char)(p["+to_str(target)+"] + k);\n")
      } elif action == 1 {
         out = builder_append(out,"  u.q = buf["+to_str(b)+"]; u.w["+to_str(_draw(state,2))+
            "] ^= k; buf["+to_str((b+1)%8)+"] = u.q;\n")
      } elif action == 2 {
         def raw = (a+7)%61
         def target = raw == 0 ? 1 : raw
         out = builder_append(out,"  memcpy(&t, p + "+to_str(a%61)+
            ", sizeof t); t += k; memcpy(p + "+to_str(target)+", &t, sizeof t);\n")
      } elif action == 3 {
         def h0 = _draw(state,4)
         def h1 = _draw(state,4)
         out = builder_append(out,"  u.q = buf["+to_str(b)+"]; u.h["+to_str(h0)+
            "] = (uint16_t)(u.h["+to_str(h1)+"] * 3 + k); buf["+to_str(b)+"] = u.q;\n")
      } elif action == 4 {
         out = builder_append(out,"  buf["+to_str(b)+"] = (buf["+to_str((b+3)%8)+
            "] << (k & 31)) | (buf["+to_str((b+5)%8)+"] >> 7);\n")
      } else {
         out = builder_append(out,"  { unsigned char *q = p + "+to_str(a%62)+
            "; q[0] ^= (unsigned char)k; q[1] += q[0]; }\n")
      }
   }
   out = builder_append(out,"}\nint main(void) {\n  for (int i = 0; i < 8; ++i) buf[i] = "+
      to_str(1+_draw(state,1<<20))+"u * (i + 1);\n")
   def calls = 3+_draw(state,5)
   for c in range(calls) {
      out = builder_append(out,"  poke("+to_str(_draw(state,1<<16))+"u);\n")
   }
   out = builder_append(out,"  for (int i = 0; i < 8; ++i) mix(buf[i]);\n")
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn gnu_case(str seed) str {
   "Render one deterministic GNU-extension fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0x4cc3,0x7537,0x65cc,0x5899],23)
   mut ptr out = Builder(4096)
   out = _header(out,true)
   out = builder_append(out,"struct __attribute__((packed)) P { uint8_t a; uint32_t b; uint16_t c; uint64_t d; };\n")
   out = builder_append(out,"static struct P gp = {1, 2, 3, 4};\n")
   out = builder_append(out,"static uint64_t tab[4] __attribute__((aligned(32))) = {1, 2, 3, 4};\n")
   out = builder_append(out,"static __attribute__((noinline)) uint64_t f(uint64_t x, uint64_t y) {\n")
   out = builder_append(out,"  uint64_t r = x;\n")
   def stmts = 4+_draw(state,8)
   for i in range(stmts) {
      def action = _draw(state,9)
      if action == 0 {
         out = builder_append(out,"  r += (uint64_t)__builtin_popcountll(r ^ y);\n")
      } elif action == 1 {
         out = builder_append(out,"  r ^= (uint64_t)__builtin_clzll(r | 1) + y;\n")
      } elif action == 2 {
         out = builder_append(out,"  r = __builtin_bswap64(r) + (uint64_t)__builtin_ctzll(y | 1);\n")
      } elif action == 3 {
         out = builder_append(out,"  r += __builtin_bswap32((uint32_t)y);\n")
      } elif action == 4 {
         out = builder_append(out,"  __asm__(\"addq %1, %0\" : \"+r\"(r) : \"r\"(y));\n")
      } elif action == 5 {
         out = builder_append(out,"  __asm__ volatile(\"\" ::: \"memory\");\n  gp.b += (uint32_t)r; gp.c ^= (uint16_t)y; gp.d += gp.b;\n")
      } elif action == 6 {
         out = builder_append(out,"  tab[(r >> 3) & 3] += __builtin_expect(r & 1, 0) ? y : r;\n")
      } elif action == 7 {
         out = builder_append(out,"  { uint64_t o; r += __builtin_add_overflow(r, y, &o) ? 5 : o; }\n")
      } else {
         out = builder_append(out,"  r = (r << 5) | (r >> 59);\n")
      }
   }
   out = builder_append(out,"  return r + gp.a + gp.d;\n}\nint main(void) {\n")
   def calls = 3+_draw(state,5)
   for c in range(calls) {
      def hi = _draw(state,1<<30)
      def lo = _draw(state,1<<20)
      def third = _draw(state,1<<24)
      out = builder_append(out,"  mix(f("+to_str((hi<<20)|lo)+"ull, "+to_str(third)+"u));\n")
   }
   out = builder_append(out,"  for (int i = 0; i < 4; ++i) mix(tab[i]);\n  mix(gp.b); mix(gp.c);\n")
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn atomic_supported_case(str seed) str {
   "Render one deterministic supported-atomic fixture from a 16-digit hexadecimal seed."
   def words = _words(seed)
   if words.len != 4 { return "" }
   def state = _rng_state(words,[0x642f,0x78bd,0x1d64,0xa076],31)
   mut ptr out = Builder(8192)
   out = _header(out,true)
   def types = ["uint8_t","uint16_t","uint32_t","uint64_t"]
   for i in range(4) {
      out = builder_append(out,"static "+types[i]+" a"+to_str(i)+" = "+
         to_str(_draw(state,65536))+"u;\n")
   }
   out = builder_append(out,"static __attribute__((noinline)) void step(uint64_t k) {\n")
   out = builder_append(out,"  uint64_t x = k, y = k ^ 31;\n")
   out = builder_append(out,"  __asm__(\"addq %1, %0\" : \"+r\"(x) : \"r\"(y) : \"cc\");\n")
   out = builder_append(out,"  __asm__(\"subq %1, %0\" : \"+r\"(x) : \"r\"(k));\n")
   out = builder_append(out,"  mix(x);\n")
   for i in range(4) {
      def ai = "a"+to_str(i)
      def add = _draw(state,6)
      def sub = _draw(state,6)
      def exch = _draw(state,6)
      out = builder_append(out,"  mix(__atomic_fetch_add(&"+ai+", x, "+to_str(add)+"));\n")
      out = builder_append(out,"  mix(__atomic_fetch_sub(&"+ai+", y, "+to_str(sub)+"));\n")
      out = builder_append(out,"  mix(__atomic_exchange_n(&"+ai+", k, "+to_str(exch)+"));\n")
      out = builder_append(out,"  mix(__sync_fetch_and_add(&"+ai+", y));\n")
      out = builder_append(out,"  mix(__sync_fetch_and_sub(&"+ai+", x));\n")
      out = builder_append(out,"  mix(__sync_lock_test_and_set(&"+ai+", k ^ x));\n")
      out = builder_append(out,"  mix(__atomic_load_n(&"+ai+", __ATOMIC_RELAXED));\n")
      out = builder_append(out,"  __atomic_store_n(&"+ai+", y, __ATOMIC_RELAXED);\n")
      out = builder_append(out,"  mix(__atomic_load_n(&"+ai+", __ATOMIC_CONSUME));\n")
      out = builder_append(out,"  __atomic_store_n(&"+ai+", x, __ATOMIC_RELEASE);\n")
      out = builder_append(out,"  mix(__atomic_load_n(&"+ai+", __ATOMIC_ACQUIRE));\n")
      out = builder_append(out,"  __atomic_store_n(&"+ai+", k, __ATOMIC_SEQ_CST);\n")
      out = builder_append(out,"  mix(__atomic_load_n(&"+ai+", __ATOMIC_SEQ_CST));\n")
      if i >= 2 {
         out = builder_append(out,"  mix(__sync_val_compare_and_swap(&"+ai+", k, x));\n")
         out = builder_append(out,"  mix(__sync_bool_compare_and_swap(&"+ai+", x, y));\n")
         out = builder_append(out,"  mix(__sync_bool_compare_and_swap(&"+ai+", y ^ 1, k));\n")
         out = builder_append(out,"  mix(__sync_val_compare_and_swap(&"+ai+", y ^ 1, k));\n")
      }
      out = builder_append(out,"  { __typeof__("+ai+") e = __atomic_load_n(&"+ai+
         ", 0); mix(__atomic_compare_exchange_n(&"+ai+
         ", &e, k | 1, 0, 5, 5)); mix(e); }\n")
      out = builder_append(out,"  { __typeof__("+ai+") e = (__typeof__("+ai+
         "))(__atomic_load_n(&"+ai+", 0) ^ 1); mix(__atomic_compare_exchange_n(&"+ai+
         ", &e, y, 1, 4, 2)); mix(e); }\n")
      out = builder_append(out,"  mix(__atomic_fetch_and(&"+ai+", x | 3, 4));\n")
      out = builder_append(out,"  mix(__atomic_fetch_or(&"+ai+", y, 5));\n")
      out = builder_append(out,"  mix(__atomic_fetch_xor(&"+ai+", x >> 1, 2));\n")
      out = builder_append(out,"  mix(__atomic_fetch_nand(&"+ai+", y | 1, 0));\n")
      out = builder_append(out,"  mix(__atomic_or_fetch(&"+ai+", x | 1, 5));\n")
      out = builder_append(out,"  mix(__sync_fetch_and_xor(&"+ai+", y));\n")
      out = builder_append(out,"  mix(__sync_and_and_fetch(&"+ai+", x | 7));\n")
      out = builder_append(out,"  mix(__atomic_nand_fetch(&"+ai+", y | 1, 3));\n")
      out = builder_append(out,"  mix(__sync_fetch_and_or(&"+ai+", x | 1));\n")
      out = builder_append(out,"  mix(__sync_nand_and_fetch(&"+ai+", y | 3));\n")
      out = builder_append(out,"  mix(__atomic_and_fetch(&"+ai+", k | 7, 2));\n")
      out = builder_append(out,"  mix(__atomic_xor_fetch(&"+ai+", y, 4));\n")
      out = builder_append(out,"  mix(__sync_fetch_and_and(&"+ai+", x));\n")
      out = builder_append(out,"  mix(__sync_fetch_and_nand(&"+ai+", y));\n")
      out = builder_append(out,"  mix(__sync_or_and_fetch(&"+ai+", k));\n")
      out = builder_append(out,"  mix(__sync_xor_and_fetch(&"+ai+", x));\n")
      out = builder_append(out,"  mix(__atomic_load_n(&"+ai+", 0));\n")
   }
   out = builder_append(out,"  __sync_synchronize();\n}\nint main(void) {\n")
   for i in range(5) {
      def hi = _draw(state,1<<30)
      def lo = _draw(state,1<<30)
      out = builder_append(out,"  step("+to_str((hi<<32)|lo)+"ull);\n")
   }
   for i in range(4) {
      out = builder_append(out,"  mix(a"+to_str(i)+");\n")
   }
   out = _epilogue(out)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn repro(list r) str {
   "Render the failing-case reproduction report written beside an artifact."
   if r.len < 13 { return "" }
   def int opt_count = atoi(r[12])
   if opt_count < 0 || opt_count > 100000 || r.len != 13 + opt_count { return "" }
   def str gen = r[0]
   def str gen_name = gen == "1" ? "builtin" : (gen == "2" ? "yarpgen" : "csmith")
   def str seed = r[1]
   def str next = r[2]
   mut ptr out = Builder(512)
   out = builder_append(out,"generator: "+gen_name+"\nseed: "+seed+"\nstatus: "+r[3]+
      "\ndetail: "+r[4]+"\n")
   out = builder_append(out,"reference: "+r[5]+" ("+r[6]+")\nnyc: "+r[8]+
      "\nnyc sha256: "+r[9]+"\nlevels:")
   mut list opts = []
   for i in range(opt_count) {
      opts = opts.append(r[13+i])
      out = builder_append(out," "+r[13+i])
   }
   out = builder_append(out,"\nreproduce:\n")
   if gen == "1" {
      out = builder_append(out,"  ny-fuzz gen --seed "+seed+" --profile "+r[10]+
         (r[11] == "1" ? " --small" : "")+" > p.c\n")
   } elif gen == "2" {
      out = builder_append(out,"  yarpgen --std=c --seed="+next+" --out-dir=.\n")
   } else {
      out = builder_append(out,"  csmith --seed "+seed+" --output p.c\n")
   }
   out = builder_append(out,"  ny-fuzz run --nyc "+r[7]+" --ref "+r[5]+" --seeds "+seed+
      ":"+next+" --gen "+gen_name+" --opts "+
      (opts.len > 0 ? join(opts,",") : ""))
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn summary(list r) str {
   "Format the six outcome counters and the native compiler cost sample."
   r[0]+" cases: "+r[1]+" ok, "+r[2]+" invalid, "+r[3]+" unsupported by NYC, "+
   r[4]+" oracle disputes, "+r[5]+" miscompiled, "+r[6]+" link failures\n"+
   "nyc compile cost: "+r[7]+" compiles, "+r[8]+" ms CPU each, peak RSS "+r[9]+" MB"
}

fn promotion(str id,str kind) list {
   "Relative leaves of one immutable corpus entry, in copy order."
   if id.len==0 || id.len>255 || id=="." || id==".." { return [] }
   for i in range(id.len) {
      def c=load8(id,i)
      if c<32 || c==47 || c==92 || c==58 || c==127 { return [] }
   }
   if kind=="creal" { return ["case.c"] }
   if kind=="generated" { return ["case.c","case.ny","case.nytrix.json"] }
   []
}
