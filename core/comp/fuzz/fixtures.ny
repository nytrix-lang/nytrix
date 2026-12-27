;; Deterministic C variadic-call fixtures for ny-fuzz gen --profile va.
module core.comp.fuzz.fixtures(varargs_case, summary)
use core
use core.str (hex_val, join)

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
   if seed.len != 16 { return "" }
   mut list<int> words = []
   for i in [12,8,4,0] {
      mut int word = 0
      for j in range(4) {
         def digit = hex_val(load8(seed,i+j))
         if digit < 0 || digit > 15 { return "" }
         word = 16*word+digit
      }
      words = words.append(word)
   }
   def state = _mul(words,[0x642f,0x78bd,0x1d64,0xa076])
   mut int carry = 13
   for i in range(4) {
      carry += state[i]
      state[i] = carry & 65535
      carry = carry >> 16
   }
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

fn summary(list r) str {
   "Format the six outcome counters and the native compiler cost sample."
   r[0]+" cases: "+r[1]+" ok, "+r[2]+" invalid, "+r[3]+" unsupported by NYC, "+
   r[4]+" oracle disputes, "+r[5]+" miscompiled, "+r[6]+" link failures\n"+
   "nyc compile cost: "+r[7]+" compiles, "+r[8]+" ms CPU each, peak RSS "+r[9]+" MB"
}
