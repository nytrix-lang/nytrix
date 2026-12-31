;; Explicit host capabilities and isolated, deterministic test implementations.
module core.os.services(Clock, Files, Output, host_clock, host_files, stdout,
   manual, memory, capture, advance, now, read, write, emit, captured, timers, after, cancel, due)
use core
use core.os as os
use core.os.time as time

enum Clock { RealClock, ManualClock(list cell) }

enum Files { Disk, MemoryFiles(dict entries) }

enum Output { Console, Buffer(list lines) }
fn host_clock() Clock { Clock.RealClock }

fn host_files() Files { Files.Disk }

fn stdout() Output { Output.Console }

fn manual(int milliseconds=0) Clock {
   "Creates a monotonic clock advanced by the caller."
   Clock.ManualClock([milliseconds])
}

fn memory() Files {
   "Creates an isolated string store. Paths are literal keys."
   Files.MemoryFiles({})
}

fn capture() Output { Output.Buffer([""]) }

fn now(Clock clock) int {
   "Monotonic milliseconds in the chosen clock domain."
   match clock {
      Clock.RealClock -> time.monotonic_ns() / 1000000
      Clock.ManualClock(cell) -> int(cell[0])
   }
}

fn advance(Clock clock, int milliseconds) bool {
   "Advance a manual clock. A real clock never sleeps or changes here."
   if milliseconds < 0 { return false }
   match clock {
      Clock.RealClock -> false
      Clock.ManualClock(cell) -> {
         cell[0] = int(cell[0]) + milliseconds
         true
      }
   }
}

fn read(Files fs, str path) Result<str,int> {
   match fs {
      Files.Disk -> os.file_read(path)
      Files.MemoryFiles(entries) -> {
         if !entries.contains(path) { return err(2) }
         ok(entries[path])
      }
   }
}

fn write(Files fs, str path, str data) Result<int,int> {
   match fs {
      Files.Disk -> os.file_write(path,data)
      Files.MemoryFiles(entries) -> {
         entries[path] = data
         ok(data.len)
      }
   }
}

fn emit(Output sink, str line) int {
   match sink {
      Output.Console -> { print(line) }
      Output.Buffer(lines) -> { lines[0] = to_str(lines[0]) + line + "\n" }
   }
   0
}

fn captured(Output sink) str {
   match sink {
      Output.Console -> ""
      Output.Buffer(lines) -> to_str(lines[0])
   }
}

fn timers(Clock clock) dict {
   "A caller-driven message queue ordered by deadline, then insertion order."
   {"clock":clock,"next":1,"pending":[]}
}

fn after(dict queue, int delay_ms, any message) int {
   "Schedules a message. Returns zero for invalid delay or a full queue."
   def pending = queue["pending"]
   if delay_ms < 0 || pending.len >= 4096 { return 0 }
   def at = now(queue["clock"])
   def deadline = at + delay_ms
   if deadline < at { return 0 }
   def int ticket = queue["next"]
   queue["next"] = ticket + 1
   mut next = []
   mut placed = false
   for entry in pending {
      if !placed && int(entry[0]) > deadline {
         next = next.append([deadline,ticket,message])
         placed = true
      }
      next = next.append(entry)
   }
   if !placed { next = next.append([deadline,ticket,message]) }
   queue["pending"] = next
   ticket
}

fn cancel(dict queue, int ticket) bool {
   "Removes a pending message by ticket. Completed and cancelled tickets are inert."
   mut next = []
   def pending = queue["pending"]
   for entry in pending {
      if int(entry[1]) != ticket { next = next.append(entry) }
   }
   queue["pending"] = next
   next.len < pending.len
}

fn due(dict queue) list {
   "Drains ready messages once, taking one clock snapshot and never sleeping."
   def at = now(queue["clock"])
   mut next = []
   mut ready = []
   for entry in queue["pending"] {
      if int(entry[0]) <= at { ready = ready.append(entry[2]) }
      else { next = next.append(entry) }
   }
   queue["pending"] = next
   ready
}
