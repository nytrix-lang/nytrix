use core
use core.test
use core.os.services as s
use core.os.fixture as fixture

test "isolated providers" tag "services" {
   def a = s.memory()
   def b = s.memory()
   def sink = s.capture()
   assert_eq(unwrap(s.write(a,"key","hello")),5)
   assert(!is_ok(s.read(b,"key")))
   _ = s.emit(sink,unwrap(s.read(a,"key")))
   assert_eq(s.captured(sink),"hello\n")
   assert_eq(s.captured(s.capture()),"")
}

test "manual fixture deadline" tag "services" {
   def clock = s.manual(500)
   def fx = fixture.start_with_clock(clock,0,10,[9,13])
   assert_eq(fixture.tick_ui(fx),1)
   assert_eq(fixture.next_ui_key(fx),9)
   assert(!s.advance(clock,-1))
   assert(s.advance(clock,9))
   assert_eq(fixture.tick_ui(fx),1)
   assert_eq(fixture.next_ui_key(fx),13)
   assert(s.advance(clock,1))
   assert_eq(fixture.tick_ui(fx),0)
   assert_eq(fixture.exit_status(fx),124)
}

test "deadline order and cancellation" tag "services" {
   def clock = s.manual()
   def q = s.timers(clock)
   def later = s.after(q,20,"late")
   def first = s.after(q,10,"first")
   def second = s.after(q,10,"second")
   assert(first != second)
   assert_eq(s.after(q,-1,"invalid"),0)
   assert(s.cancel(q,later))
   assert(!s.cancel(q,later))
   assert_eq(s.due(q),[])
   assert(s.advance(clock,10))
   assert_eq(s.due(q),["first","second"])
   assert(!s.cancel(q,first))
   assert(s.advance(clock,20))
   assert_eq(s.due(q),[])
}
