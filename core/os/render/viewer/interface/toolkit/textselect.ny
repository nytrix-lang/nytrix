;; Opt-in read-only text blocks share GUI pointer, focus and clipboard ownership.
module core.os.render.viewer.interface.toolkit.textselect(select,draw_demo)
use core
use core.os.render.viewer.interface.toolkit.gui as gui

fn select(any id,str label,str value,f64 width=0.0) str {
   "Draw a read-only text block and return the selected UTF-8 substring."
   gui.text_select(id,label,value,width)
}

fn draw_demo(dict state) {
   gui.text_colored("Select text with the pointer or keyboard; Ctrl/Cmd+A and C copy. Typing never modifies it.","text_dim")
   state["selected"]=select("readonly_demo","Read-only report",
      "Nytrix · Unicode UTF-8\nSignal path: Oscillator → Filter → Output\nRésumé · π = 3.14159 · 音楽")
   gui.text_colored("An adjacent editable field retains its own focus and input.","text_dim")
   state["readonly_neighbor"]=gui.input_text("readonly_neighbor","Editable",to_str(state.get("readonly_neighbor","")))
}
