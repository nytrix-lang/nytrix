use core
use core.os.args as cli
use core.os.subprocess (run_capture)
use core.str as str

fn _hex_value(str text) int {
   mut value = 0
   mut i = 0
   if str.startswith(text, "0x") { i = 2 }
   if i >= text.len { return -1 }
   while i < text.len {
      def digit = str.find("0123456789abcdef", str.str_slice(text, i, i + 1))
      if digit < 0 { return -1 }
      value = value * 16 + digit
      i += 1
   }
   value
}

fn _symbol_for(str module_path, int offset) str {
   def result = run_capture(["nm", "-n", "--defined-only", module_path], [], nil, false)
   if int(result.get("code", 127)) != 0 {
      eprint("crash-symbolize: nm failed for " + module_path)
      return ""
   }
   def lines = str.split(to_str(result.get("stdout", "")), "\n")
   mut best = ""
   mut distance = -1
   mut i = 0
   while i < lines.len {
      def fields = str.split_words(to_str(lines.get(i, "")))
      if fields.len >= 3 {
         def address = _hex_value(to_str(fields.get(0, "")))
         mut target = offset
         mut pass = 0
         while pass < 2 {
            if pass == 1 { target = offset + 4194304 }
            if address >= 0 && address <= target && (distance < 0 || target - address < distance) {
               distance = target - address
               best = to_str(fields.get(2, ""))
            }
            pass += 1
         }
      }
      i += 1
   }
   if best.len == 0 { return "" }
   best + "+" + to_str(distance)
}

fn _symbolize_line(str line) {
   print(line)
   def fields = str.split_words(line)
   mut i = 0
   while i < fields.len {
      def token = to_str(fields.get(i, ""))
      def plus = str.find(token, "+0x")
      if plus >= 0 {
         def module_path = str.str_slice(token, 0, plus)
         def offset = _hex_value(str.str_slice(token, plus + 1, token.len))
         if module_path.len > 0 && offset >= 0 {
            def symbol = _symbol_for(module_path, offset)
            if symbol.len > 0 { print("    -> " + symbol) }
         }
         return
      }
      i += 1
   }
}

#main {
   def argv = cli.positionals()
   if argv.len != 1 {
      eprint("usage: crash-symbolize.ny CRASH-OUTPUT")
      exit(2)
   }
   def path = to_str(argv.get(0))
   match file_read(path) {
      ok(contents) -> {
         def lines = str.split(contents, "\n")
         mut i = 0
         while i < lines.len {
            def line = to_str(lines.get(i, ""))
            if line.len > 0 && str.find(line, "NYTRIX-CRASH") >= 0 {
               _symbolize_line(line)
            }
            i += 1
         }
      }
      err(_) -> {
         eprint("crash-symbolize: could not read " + path)
         exit(1)
      }
   }
}
