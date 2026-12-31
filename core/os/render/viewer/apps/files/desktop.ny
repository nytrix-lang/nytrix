;; Open a desktop terminal with its own working directory. Never pass a path
;; through a shell or change the process directory shared by other tabs.
module core.os.render.viewer.apps.files.desktop(terminal, launch, default_available, open_default)
use core
use core.os (env)
use core.os.path as path
use core.os.fs as fs
use core.os.process as process
use core.os.render.viewer.apps.files.browser.locations as loc

fn _executable(str file) bool {
   path.is_abs(file) && fs.is_file(file) && __access(file, __tag(1)) == 0
}

fn terminal() str {
   #linux {
      if !_executable("/usr/bin/env") || !_executable("/usr/bin/setsid") { return "" }
      def preferred = env("TERMINAL")
      if is_str(preferred) && preferred != "" {
         if _executable(preferred) { return preferred }
         if !path.has_sep(preferred) && _executable("/usr/bin/" + preferred) { return "/usr/bin/" + preferred }
      }
      for name in ["xdg-terminal-exec", "x-terminal-emulator", "gnome-terminal", "konsole", "xfce4-terminal", "kitty", "alacritty", "xterm"] {
         def candidate = "/usr/bin/" + name
         if _executable(candidate) { return candidate }
      }
   } #endif
   ""
}

fn launch(str folder) bool {
   if !path.is_abs(folder) || !fs.is_dir(folder) { return false }
   def app = terminal()
   if app == "" { return false }
   process.run("/usr/bin/setsid", ["--fork", "/usr/bin/env", "--chdir=" + folder, "PWD=" + folder, app]) == 0
}

fn default_available() bool {
   #linux { return _executable("/usr/bin/gio") && _executable("/usr/bin/setsid") } #endif
   false
}

fn open_default(str file) bool {
   "Ask the desktop MIME association service to open an explicitly selected file."
   if !default_available() || !path.is_abs(file) || !fs.is_file(file) { return false }
   def uri=loc.file_uri(file)
   uri!="" && process.run("/usr/bin/setsid",["--fork","/usr/bin/gio","open","--",uri])==0
}
