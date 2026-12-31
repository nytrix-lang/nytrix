;; Standalone terminal command-line policy and shell launch specification.
module core.os.render.viewer.apps.term.cli(color, diag, verbose, has_help, print_help, command_line, should_direct, run_direct, launch_spec)
use core
use core.common as common
use core.str as str
use core.os.process as process
use core.os.render.viewer.apps.term.vterm as vterm

fn _term_cli_color(str code, str text) str {
   if common.env_truthy("NO_COLOR") { return text }
   def esc = chr(27)
   esc + "[" + code + "m" + text + esc + "[0m"
}

fn color(str code,str text) str { _term_cli_color(code,text) }

fn diag(str label, any value) any {
   eprint("  " + _term_cli_color("90", label + ": ") + to_str(value))
   0
}

fn verbose(list cli_argv) bool {
   mut i = 1
   while i < cli_argv.len {
      def str a = str.lower(str.strip(to_str(cli_argv.get(i, ""))))
      if a == "-v" || a == "--verbose" || a == "-vv" || a == "-vvv" || a == "--debug" || a == "--debug-deep" { return true }
      i += 1
   }
   false
}

fn has_help(list cli_argv) bool {
   mut i = 1
   while i < cli_argv.len {
      def str a = str.lower(str.strip(to_str(cli_argv.get(i, ""))))
      if a == "-h" || a == "--help" || a == "help" { return true }
      i += 1
   }
   false
}

fn _term_help_line(str left, str right) any {
   print("  " + _term_cli_color("1;36", left) + "  " + right)
   0
}

fn print_help() any {
   print(_term_cli_color("1;37", "Nytrix Terminal"))
   print(_term_cli_color("90", "GPU terminal emulator / shell runner"))
   print("")
   print(_term_cli_color("1;33", "Usage"))
   print("  ./make ny core/os/render/viewer/apps/term/app.ny " + _term_cli_color("36", "[options]") + " " + _term_cli_color("90", "[shell command]") )
   print("")
   print(_term_cli_color("1;33", "Renderer"))
   _term_help_line("-gl, --gl", "use OpenGL")
   _term_help_line("-vk, --vk", "use Vulkan")
   _term_help_line("-auto", "auto-select renderer")
   _term_help_line("-mock, -cpu", "software/headless mock renderer")
   _term_help_line("Ctrl+Shift+F", "search screen and scrollback, Enter next, Shift+Enter previous, Esc restore")
   _term_help_line("Ctrl+Shift+Home/End", "oldest output or follow the live terminal")
   _term_help_line("--window", "force GUI terminal even for simple commands")
   _term_help_line("--direct", "force direct host-terminal command passthrough")
   print("")
   print(_term_cli_color("1;33", "Debug"))
   _term_help_line("-v, --verbose", "bounded startup/input/render diagnostics")
   _term_help_line("-vv", "compact deep diagnostics/profiler summaries")
   _term_help_line("--trace-spam", "last-resort per-stage/per-glyph/per-frame tracing")
   print("")
   print(_term_cli_color("1;33", "Useful env"))
   _term_help_line("NY_TERM_PADDING=n", "terminal inset in pixels (0–32)")
   _term_help_line("NY_TERM_FONT_REG=path", "regular font override")
   _term_help_line("NY_TERM_FONT_BOLD/ITAL/EMOJI=path", "optional weight and emoji font overrides")
   _term_help_line("NY_TERM_FONT_FILTER=nearest|linear", "terminal font filtering")
   _term_help_line("NY_TERM_EMOJI_FONT_FILTER=nearest|linear", "emoji font filtering")
   _term_help_line("NY_TERM_EMOJI=0|1", "toggle emoji fallback")
   _term_help_line("NY_TERM_FONT_TRACE=1", "print one concise resolved-font diagnostic")
   _term_help_line("NY_TERM_WRITE_TIMEOUT_MS=n", "bound retries when the PTY input buffer is full")
   _term_help_line("NY_TERM_UPDATE_BUDGET_MS=n", "PTY update budget per frame")
   _term_help_line("NY_TERM_STAY_OPEN_ON_EXIT=1", "keep window open after shell exits")
   _term_help_line("NY_TERM_DIRECT=0|1", "toggle direct passthrough for non-interactive commands")
   _term_help_line("NY_UI_HEADLESS=1", "headless/mock surface mode")
   _term_help_line("NY_VK_SAFE_TEXT=1", "force slow Vulkan text fallback for driver debugging")
   _term_help_line("NY_VK_FAST_TEXT=0", "disable Vulkan atlas fast text")
   _term_help_line("NY_VK_TEXTURE_TEXT=1", "debug Vulkan texture-atlas TTF path")
   print("")
   print(_term_cli_color("1;33", "Examples"))
   print("  ./make ny core/os/render/viewer/apps/term/app.ny -v -gl")
   print("  ./make ny core/os/render/viewer/apps/term/app.ny -vk htop")
   print("  ./make ny core/os/render/viewer/apps/term/app.ny id")
   print("  ./make ny core/os/render/viewer/apps/term/app.ny --window id")
   0
}

fn _force_window(list cli_argv) bool {
   mut i = 1
   while i < cli_argv.len {
      def str a = str.lower(str.strip(to_str(cli_argv.get(i, ""))))
      if a == "--window" || a == "--gui" || a == "--term" || a == "--terminal" || a == "--no-direct" { return true }
      i += 1
   }
   common.env_truthy("NY_TERM_FORCE_WINDOW") || common.env_truthy("NY_TERM_GUI_COMMAND")
}

fn _force_direct(list cli_argv) bool {
   mut i = 1
   while i < cli_argv.len {
      def str a = str.lower(str.strip(to_str(cli_argv.get(i, ""))))
      if a == "--direct" || a == "--run-direct" || a == "--host" { return true }
      i += 1
   }
   common.env_truthy("NY_TERM_DIRECT")
}

fn command_line(list cli_argv) str {
   mut line = ""
   mut passthrough = false
   mut i = 1
   while i < cli_argv.len {
      def arg = to_str(cli_argv.get(i, ""))
      if passthrough {
         if line.len > 0 { line = line + " " }
         line = line + arg
      } elif arg == "--" {
         passthrough = true
      } elif !_backend_flag(arg) {
         if line.len > 0 { line = line + " " }
         line = line + arg
      }
      i += 1
   }
   str.strip(line)
}

fn _first_command(list cli_argv) str {
   mut passthrough = false
   mut i = 1
   while i < cli_argv.len {
      def arg = to_str(cli_argv.get(i, ""))
      if passthrough { return str.lower(str.strip(arg)) }
      if arg == "--" {
         passthrough = true
      } elif !_backend_flag(arg) {
         return str.lower(str.strip(arg))
      }
      i += 1
   }
   ""
}

fn _interactive_command(str cmd) bool {
   def str c = str.lower(str.strip(cmd))
   c == "" ||
   c == "bash" || c == "zsh" || c == "fish" || c == "sh" || c == "tmux" || c == "screen" ||
   c == "htop" || c == "btop" || c == "top" || c == "nvim" || c == "vim" || c == "vi" || c == "nano" ||
   c == "less" || c == "more" || c == "man" || c == "ssh" || c == "ftp" || c == "sftp" ||
   c == "python" || c == "python3" || c == "node" || c == "lua" || c == "ny"
}

fn should_direct(list cli_argv) bool {
   def line = command_line(cli_argv)
   if line.len == 0 { return false }
   if _force_window(cli_argv) { return false }
   if _force_direct(cli_argv) { return true }
   if common.env_present("NY_TERM_DIRECT") { return common.env_truthy("NY_TERM_DIRECT") }
   !_interactive_command(_first_command(cli_argv))
}

fn run_direct(list cli_argv) int {
   def line = command_line(cli_argv)
   if line.len == 0 { return 0 }
   mut sh = "/bin/sh"
   #windows { sh = "cmd" } #endif
   mut args = [sh, "-lc", line]
   #windows { args = ["cmd", "/c", line] } #endif
   process.run(sh, args)
}

fn launch_spec(list cli_argv) dict {
   def login_pref = common.env_truthy("NY_TERM_LOGIN")
   def shell_path = vterm.default_shell_path()
   def line = command_line(cli_argv)
   mut dict spec = dict(3)
   spec["path"] = shell_path
   if line.len == 0 {
      spec["args"] = vterm.default_shell_args(login_pref)
      spec["command"] = false
      return spec
   }
   spec["args"] = ["-lc", line]
   spec["command"] = true
   spec
}

fn _backend_flag(any arg) bool {
   def str a = str.lower(str.strip(to_str(arg)))
   a == "-gl" || a == "--gl" ||
   a == "-opengl" || a == "--opengl" ||
   a == "-webgl" || a == "--webgl" ||
   a == "-vk" || a == "--vk" ||
   a == "-vulkan" || a == "--vulkan" ||
   a == "-mock" || a == "--mock" ||
   a == "-cpu" || a == "--cpu" ||
   a == "-software" || a == "--software" ||
   a == "-auto" || a == "--auto" || a == "--render-auto" ||
   a == "-h" || a == "--help" || a == "help" ||
   a == "-v" || a == "--verbose" || a == "-vv" || a == "-vvv" || a == "--debug" ||
   a == "--debug-deep" || a == "-trace" || a == "--trace" ||
   a == "-trace-ui" || a == "--trace-ui" || a == "--trace-spam" ||
   a == "--window" || a == "--gui" || a == "--term" || a == "--terminal" || a == "--no-direct" ||
   a == "--direct" || a == "--run-direct" || a == "--host"
}
