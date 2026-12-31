;; Keywords: editor commands actions keymap palette os ui render viewer text
;; Command registry and action dispatch helpers for editor tools and keymaps.
;; References:
;; - core.os.render.viewer.apps.editor.input.keychord
module core.os.render.viewer.apps.editor.input.commands(
   commands, all_commands, enabled, with_tag, by_id, id_for_chord, which_key, has_id,
   config, set_enabled, is_enabled, toggle, toggles, row_id, row_key, row_tag,
   keymap, set_keymap, keymap_names, bindings_for, describe_chord,
   rebind, unbind, user_bindings, parse_bindings, load_bindings_file,
   has_chord_prefix, has_context_bindings, help_rows
)

use core
use core.str as str
use core.os (env, file_read)

def _COMMANDS = [
   ["Scene viewport", "workspace-scene", "C-Shift-g", "open the current glTF model or resume Scene, press again to return", "ui"],
   ["Input settings", "workspace-input", "", "open the input monitor tool for keyboard, pointer and gamepads; Esc returns to editor", "ui"],
   ["Sound player", "workspace-audio", "", "browse and play audio assets without opening Studio", "ui"],
   ["Studio · Open DAW", "open-daw", "C-Shift-u", "open or resume the music project in this window, press again to return", "ui"],
   ["Files sidebar", "workspace-files", "C-Shift-m", "switch focus between Files and the editor", "file"],
   ["Browse files", "browse-files", "C-SPC w f", "focus the integrated Files sidebar", "file"],
   ["Expand Files", "file-manager", "C-SPC w m", "expand the same file browser across the window; Ctrl+Shift+M returns", "ui"],
   ["System processes", "system-processes", "C-SPC w P", "inspect processes in the editor detail area", "ui"],
   ["System performance", "system-performance", "C-SPC w S", "inspect CPU, memory and hardware in the editor detail area", "ui"],
   ["System network", "system-network", "C-SPC w N", "inspect network activity in the editor detail area", "ui"],
   ["Disk usage and devices", "disk-usage", "C-SPC w u", "analyze folder sizes and mounted storage in the editor detail area", "ui"],
   ["Inspector: document information", "buffer-info", "C-SPC b i", "expand document information and navigation actions within Performance", "buffer"],
   ["Show project changes", "project-changes", "C-SPC v g", "focus the Git changes and history pane", "git"],
   ["Reveal current file in Files", "reveal-in-files", "C-SPC f j", "select the current document on disk without resetting folder tabs", "file"],
   ["Inspect current asset", "inspect-file", "C-SPC f v", "open Quick Look in the editor detail area", "file"],
   ["Compile GLSL", "shader-compile", "", "compile the current shader and show diagnostics", "run"],
   ["Save file", "save", "C-s", "write current buffer", "file"],
   ["Save as", "save-as", "C-Shift-s", "save the buffer to a chosen path", "file"],
   ["Save as", "save-as", "C-SPC f S", "save the buffer to a chosen path", "file"],
   ["Save file", "save", "C-SPC f s", "write current buffer", "file"],
   ["Save all", "save-all", "C-SPC f a", "write all file-backed buffers", "file"],
   ["Reload from disk", "reload", "C-SPC f r", "reload current file from disk", "file"],
   ["Copy file path", "copy-path", "C-SPC y p", "copy current file path", "file"],
   ["Copy relative path", "copy-relative-path", "C-SPC y r", "copy path relative to the project root", "file"],
   ["Copy line info", "copy-line-info", "C-SPC y l", "copy path:line:column", "file"],
   ["Open file", "open-file", "C-SPC f f", "open project file from command prompt", "file"],
   ["Quick open", "open-file", "C-p", "fuzzy-find a file in the project", "file"],
   ["Go to line", "goto-line", "C-g", "jump to a numbered line", "cursor"],
   ["New file", "new-file", "C-SPC f n", "create a file beside the selected/current file", "file"],
   ["Move file to Trash", "delete-file", "C-SPC f d", "move the explicit file to Desktop Trash", "file"],
   ["Undo file operation", "undo-file-op", "C-SPC f u", "restore the latest trashed file or reverted file move", "file"],
   ["Redo file operation", "redo-file-op", "C-SPC f R", "redo the latest reverted file operation", "file"],
   ["New scratch", "new-scratch", "C-SPC b s", "create an unsaved scratch page", "buffer"],
   ["Kill buffer", "kill-buffer", "C-SPC b k", "close current buffer", "buffer"],
   ["Close tab", "kill-buffer", "C-w", "close the current tab, confirming unsaved edits", "buffer"],
   ["Diff with clipboard", "diff-clipboard", "C-SPC d c", "compare buffer against clipboard side-by-side", "diff"],
   ["Run selection/section", "run", "C-SPC r r", "run selection, section, or current file", "run"],
   ["Check diagnostics", "check", "C-SPC r c", "compile/check current file", "run"],
   ["Format file", "format", "C-SPC r f", "format current file", "run"],
   ["Debug start", "debug-start", "C-SPC d d", "start configured debugger", "debug"],
   ["Debug start", "debug-start", "F8", "start configured debugger", "debug"],
   ["Debug break_point", "debug-break_point", "F9", "break at current line", "debug"],
   ["Debug break_point", "debug-break_point", "C-SPC d b", "break at current line", "debug"],
   ["Debug continue", "debug-continue", "F5", "continue debugger", "debug"],
   ["Debug continue", "debug-continue", "C-SPC d r", "continue debugger", "debug"],
   ["Debug stop", "debug-stop", "S-F5", "end the debug session", "debug"],
   ["Debug stop", "debug-stop", "C-SPC d q", "end the debug session", "debug"],
   ["Debug pause", "debug-pause", "C-SPC d z", "interrupt the running program", "debug"],
   ["Debug evaluate", "debug-eval", "C-SPC d e", "evaluate the selection or word", "debug"],
   ["Debug panel", "debug-panel", "C-SPC d w", "show or hide the debug panel", "debug"],
   ["Debug in terminal", "debug-terminal", "C-SPC d g", "run gdb in the terminal pane", "debug"],
   ["Debug next", "debug-next", "C-SPC d n", "step over", "debug"],
   ["Debug step", "debug-step", "C-SPC d s", "step into", "debug"],
   ["Debug finish", "debug-finish", "C-SPC d f", "finish current frame", "debug"],
   ["Debug backtrace", "debug-backtrace", "C-SPC d t", "print backtrace", "debug"],
   ["Debug until line", "debug-until-line", "C-SPC d u", "run until current line", "debug"],
   ["Debug jump to line", "debug-jump-line", "C-SPC d j", "jump target to current line", "debug"],
   ["Debug inspect line", "debug-inspect-line", "C-SPC d i", "print identifiers on current line", "debug"],
   ["Debug reverse continue", "debug-reverse-continue", "C-SPC d v", "reverse continue under rr/gdb record", "debug"],
   ["Debug reverse next", "debug-reverse-next", "C-SPC d p", "reverse next under rr/gdb record", "debug"],
   ["Debug reverse step", "debug-reverse-step", "C-SPC d a", "reverse step under rr/gdb record", "debug"],
   ["Debug load coredump", "debug-coredump", "C-SPC d k", "open latest coredump in gdb", "debug"],
   ["Refresh project", "refresh", "C-SPC g", "refresh tree and git status", "project"],
   ["Toggle git blame", "git-blame", "C-SPC v b", "show inline blame and hunk markers", "git"],
   ["Rename selected file", "rename", "F2", "rename the explicit file using Files", "project"],
   ["Find in buffer", "find", "C-f", "open search in the current buffer", "search"],
   ["Find in open buffers", "find-buffers", "C-Shift-f", "search all open buffers, including unsaved edits", "search"],
   ["Replace in buffer", "replace", "C-h", "open search and replace in the current buffer", "search"],
   ["Replace in buffer", "replace", "C-SPC s r", "open search and replace in the current buffer", "search"],
   ["Find next", "find-next", "F3", "jump to next search result", "search"],
   ["Find previous", "find-prev", "Shift-F3", "jump to previous search result", "search"],
   ["Replace current match", "replace-current", "C-SPC s RET", "replace the active search result", "search"],
   ["Replace all matches", "replace-all", "C-SPC s a", "replace all search results in the current buffer", "search"],
   ["Command palette", "palette", "M-x", "open command palette", "ui"],
   ["Command palette", "palette", "C-Shift-p", "open command palette", "ui"],
   ["Command palette", "palette", "C-SPC SPC", "open command palette", "ui"],
   ["Quit prompt", "quit", "ESC", "ask before closing", "ui"],
   ["Undo", "undo", "C-z", "undo edit", "edit"],
   ["Undo", "undo", "C-_", "undo edit", "edit"],
   ["Redo", "redo", "C-Shift-z", "redo edit", "edit"],
   ["Redo", "redo", "C-y", "redo edit", "edit"],
   ["Copy", "copy", "C-c", "copy selection or buffer", "edit"],
   ["Copy", "copy", "M-w", "copy selection or buffer", "edit"],
   ["Cut", "cut", "C-x", "cut selection", "edit"],
   ["Paste", "paste", "C-v", "paste clipboard, convert web content in Markdown", "edit"],
   ["Paste plain text", "paste-plain", "C-M-v", "paste without formatting", "edit"],
   ["Paste from kill ring", "kill-ring", "M-y", "search recent copied and killed text, then insert as one undoable edit", "edit"],
   ["Paste from kill ring", "kill-ring", "C-SPC e Y", "search recent copied and killed text", "edit"],
   ["Toggle live preview", "markdown-preview", "C-Shift-v", "toggle live Markdown or fragment shader preview", "ui"],
   ["View source", "view-source", "", "show only the editable source", "ui"],
   ["View live split", "view-split", "", "show the editable source and live preview", "ui"],
   ["View full preview", "view-preview", "", "show the rendered preview across the editor area", "ui"],
   ["Mark whole buffer", "mark-whole", "C-a", "select all text", "edit"],
   ["Mark whole buffer", "mark-whole", "C-SPC e a", "select all text", "edit"],
   ["Select line", "select-line", "C-l", "select current line", "edit"],
   ["Kill line", "kill-line", "C-k", "cut to end of line", "edit"],
   ["Duplicate line", "duplicate-line", "C-Shift-d", "duplicate current line", "edit"],
   ["Delete line", "delete-line", "C-Shift-k", "delete current line", "edit"],
   ["Move line up", "move-line-up", "M-UP", "move current line upward", "edit"],
   ["Move line down", "move-line-down", "M-DOWN", "move current line downward", "edit"],
   ["Join lines", "join-lines", "C-j", "join current line with next", "edit"],
   ["Join lines tight", "join-lines-tight", "C-Shift-j", "join without inserted space", "edit"],
   ["Sort lines", "sort-lines", "C-SPC e s", "sort selected lines or buffer", "edit"],
   ["Toggle comment", "toggle-comment", "C-SPC e /", "comment or uncomment selected lines", "edit"],
   ["Toggle comment", "toggle-comment", "C-/", "comment or uncomment selected lines", "edit"],
   ["Strip trailing whitespace", "strip-trailing-whitespace", "C-SPC e w", "trim trailing spaces/tabs", "edit"],
   ["Color picker", "color-picker", "C-SPC e c", "inspect hex color under cursor", "edit"],
   ["Toggle sidebar", "toggle-sidebar", "C-b", "show/hide the file sidebar", "toggle"],
   ["Toggle sidebar", "toggle-sidebar", "C-SPC t b", "show/hide the file sidebar", "toggle"],
   ["Toggle title bar", "toggle-titlebar", "C-t", "show/hide the top title bar", "toggle"],
   ["Toggle title bar", "toggle-titlebar", "C-SPC t h", "show/hide the top title bar", "toggle"],
   ["Zoom in", "zoom-in", "C-+", "increase editor and terminal font size", "ui"],
   ["Zoom in", "zoom-in", "C-=", "increase editor and terminal font size", "ui"],
   ["Zoom out", "zoom-out", "C--", "decrease editor and terminal font size", "ui"],
   ["Zoom reset", "zoom-reset", "C-0", "reset editor and terminal font size", "ui"],
   ["Previous buffer", "prev", "C-SPC b p", "previous buffer", "buffer"],
   ["Previous tab", "prev", "C-Shift-TAB", "previous buffer page", "buffer"],
   ["Next buffer", "next", "C-SPC b n", "next buffer", "buffer"],
   ["Next tab", "next", "C-TAB", "next buffer page", "buffer"],
   ["Go back", "go-back", "M-LEFT", "previous editor location", "buffer"],
   ["Go forward", "go-forward", "M-RIGHT", "next editor location", "buffer"],
   ["Go to definition", "go-definition", "F10", "jump to symbol definition", "buffer"],
   ["Go to definition", "go-definition", "M-.", "jump to symbol definition", "buffer"],
   ["Next pane", "pane-next", "C-SPC w o", "focus next visible pane", "pane"],
   ["Focus sidebar", "pane-project", "C-SPC w p", "focus the sidebar", "pane"],
   ["Focus editor", "pane-editor", "C-SPC w e", "focus editor pane", "pane"],
   ["Focus terminal", "pane-terminal", "C-SPC w t", "focus terminal pane", "pane"],
   ["Close pane", "pane-close", "C-SPC w 0", "close focused auxiliary pane", "pane"],
   ["Keep one pane", "pane-only", "C-SPC w 1", "hide auxiliary panes", "pane"],
   ["Split below", "pane-split-below", "C-SPC w 2", "open bottom terminal pane", "pane"],
   ["Split right", "pane-split-right", "C-SPC w 3", "show project pane", "pane"],
   ["Balance panes", "pane-balance", "C-SPC w =", "balance pane sizes", "pane"],
   ["Toggle fullscreen", "toggle-fullscreen", "C-SPC t f", "toggle fullscreen window", "ui"],
   ["Resize left", "pane-resize-left", "C-SPC w h", "shrink side pane", "pane"],
   ["Resize right", "pane-resize-right", "C-SPC w l", "grow side pane", "pane"],
   ["Resize up", "pane-resize-up", "C-SPC w k", "grow bottom dock", "pane"],
   ["Resize down", "pane-resize-down", "C-SPC w j", "shrink bottom dock", "pane"],
   ["Backspace", "backspace", "BACKSPACE", "delete before cursor", "edit"],
   ["Delete char", "delete-char", "DELETE", "delete under cursor", "edit"],
   ["New line", "newline", "RET", "insert newline", "edit"],
   ["Move left", "move-left", "LEFT", "move cursor left", "cursor"],
   ["Move right", "move-right", "RIGHT", "move cursor right", "cursor"],
   ["Move right", "move-right", "C-SPC m f", "move cursor right", "cursor"],
   ["Move up", "move-up", "UP", "move cursor up", "cursor"],
   ["Move down", "move-down", "DOWN", "move cursor down", "cursor"],
   ["Move down", "move-down", "C-n", "move cursor down", "cursor"],
   ["Move word left", "move-left-fast", "C-LEFT", "move to previous word boundary", "cursor"],
   ["Move word left", "move-left-fast", "M-b", "move to previous word boundary", "cursor"],
   ["Move word right", "move-right-fast", "C-RIGHT", "move to next word boundary", "cursor"],
   ["Move word right", "move-right-fast", "M-f", "move to next word boundary", "cursor"],
   ["Move block up", "move-up-fast", "C-UP", "move cursor up faster", "cursor"],
   ["Move block down", "move-down-fast", "C-DOWN", "move cursor down faster", "cursor"],
   ["Move page up", "page-up", "PGUP", "move cursor up by page", "cursor"],
   ["Move page down", "page-down", "PGDN", "move cursor down by page", "cursor"],
   ["Line start", "line-start", "HOME", "move to line start", "cursor"],
   ["Line start", "line-start", "C-SPC m a", "move to line start", "cursor"],
   ["Line end", "line-end", "END", "move to line end", "cursor"],
   ["Line end", "line-end", "C-e", "move to line end", "cursor"],
   ["Buffer start", "buffer-start", "C-SPC m p", "move to start of buffer", "cursor"],
   ["Buffer end", "buffer-end", "C-SPC m n", "move to end of buffer", "cursor"],
   ["Add cursor above", "cursor-add-above", "C-M-UP", "add an aligned cursor above", "cursor"],
   ["Add cursor above", "cursor-add-above", "M-Shift-UP", "add an aligned cursor above", "cursor"],
   ["Add cursor below", "cursor-add-below", "C-M-DOWN", "add an aligned cursor below", "cursor"],
   ["Add cursor below", "cursor-add-below", "M-Shift-DOWN", "add an aligned cursor below", "cursor"],
   ["Clear extra cursors", "cursor-clear-extra", "C-SPC m c", "clear line cursors", "cursor"],
   ["Toggle project tree", "toggle-project", "C-SPC t p", "show/hide project tree", "toggle"],
   ["Toggle outline", "toggle-outline", "C-SPC t o", "show/hide outline", "toggle"],
   ["Toggle status bar", "toggle-status", "C-SPC t s", "show/hide status bar", "toggle"],
   ["Inspector: performance", "toggle-perf", "C-M-p", "open or close the tabbed inspector (FPS, frame pacing, CPU timings)", "toggle"],
   ["Inspector: performance", "toggle-perf", "C-SPC t m", "open or close the performance inspector", "toggle"],
   ["Inspector: display", "display-settings", "C-SPC t d", "display, renderer and window settings", "toggle"],
   ["Toggle line numbers", "toggle-line-numbers", "C-SPC t n", "show/hide gutter line numbers", "toggle"],
   ["Toggle indent guides", "toggle-indent-guides", "C-SPC t i", "show/hide indentation guides", "toggle"],
   ["Toggle terminal", "toggle-terminal", "C-SPC t t", "show/hide shell terminal", "toggle"],
   ["Toggle REPL", "toggle-repl", "C-SPC t r", "show/hide Nytrix REPL terminal", "toggle"],
   ["Toggle LSP popups", "toggle-lsp-popups", "F11", "enable/disable LSP popups", "toggle"],
   ["Terminal shell", "terminal-shell", "F6", "open shell terminal", "terminal"],
   ["Nytrix REPL", "terminal-repl", "F7", "open Nytrix REPL", "terminal"],
   ["Next terminal tab", "terminal-next", "C-SPC t ]", "focus next terminal tab", "terminal"],
   ["Previous terminal tab", "terminal-prev", "C-SPC t [", "focus previous terminal tab", "terminal"],
   ["Close terminal tab", "terminal-close", "C-SPC t x", "close active terminal tab", "terminal"],
   ["LSP status", "lsp-status", "C-SPC l s", "show language server status", "lsp"],
   ["LSP start", "lsp-start", "C-SPC l l", "start configured language server", "lsp"],
   ["LSP restart", "lsp-restart", "F12", "restart configured language server", "lsp"],
   ["LSP stop", "lsp-stop", "C-SPC l q", "stop language server", "lsp"],
   ["LSP diagnostics", "lsp-diagnostics", "C-SPC l d", "show diagnostics", "lsp"],
   ["Completion popup", "lsp-complete", "C-.", "request completions", "lsp"],
   ["Completion popup", "lsp-complete", "C-SPC l c", "request completions", "lsp"],
   ["LSP hover", "lsp-hover", "C-i", "request hover info", "lsp"],
   ["LSP hover", "lsp-hover", "C-SPC l h", "request hover info", "lsp"],
   ["LSP definition", "lsp-definition", "C-SPC l g", "jump to definition via the language server", "lsp"],
   ["Find references", "lsp-references", "S-F12", "list every reference to the symbol", "lsp"],
   ["Find references", "lsp-references", "C-SPC l r", "list every reference to the symbol", "lsp"],
   ["Rename symbol", "lsp-rename", "C-SPC l n", "rename the symbol across the workspace", "lsp"],
   ["Format document", "lsp-format", "C-SPC l f", "format with the language server", "lsp"],
   ["Document symbols", "lsp-symbols", "C-SPC l o", "list symbols in this file", "lsp"],
   ["Code actions", "lsp-actions", "C-SPC l a", "apply the quick fix at the cursor", "lsp"],
   ["Signature help", "lsp-signature", "C-SPC l k", "show the call signature", "lsp"],
   ["Toggle fold", "fold-toggle", "C-SPC v t", "collapse or expand the fold at the cursor", "view"],
   ["Close fold", "fold-close", "C-SPC v c", "collapse the fold at the cursor", "view"],
   ["Open all folds", "fold-open-all", "C-SPC v o", "expand every folded region", "view"],
   ["Engine Expo", "workspace-expo", "", "open Scene with the Studio tools, labs and binary workbench", "ui"],
]

;; One modern/Emacs-inspired map, not a second editing mode. Common desktop
;; keys (C-c/x/v/a/f/p/s/g/y/w/h) ALWAYS retain their familiar meanings.
;; Emacs's buffer/window prefix lives under C-SPC x; its help prefix under
;; C-SPC h. Direct, non-conflicting motions and transient mark work everywhere.
def _INSPIRED_COMMANDS = [
   ["Save", "save", "C-SPC x s", "save current buffer", "file"],
   ["Save all", "save-all", "C-SPC x a", "save modified buffers", "file"],
   ["Find file", "open-file", "C-SPC x f", "fuzzy-find a project file", "file"],
   ["Reload buffer", "reload", "C-SPC x r", "revert to file on disk", "file"],
   ["Kill buffer", "kill-buffer", "C-SPC x k", "close buffer, asking about unsaved edits", "buffer"],
   ["Next buffer", "next", "C-SPC x RIGHT", "next buffer", "buffer"],
   ["Previous buffer", "prev", "C-SPC x LEFT", "previous buffer", "buffer"],
   ["Switch buffer", "switch-buffer", "C-SPC x b", "fuzzy-pick open buffer", "buffer"],
   ["Other window", "pane-next", "C-SPC x o", "focus next pane", "pane"],
   ["Close window", "pane-close", "C-SPC x 0", "close focused auxiliary pane", "pane"],
   ["Only window", "pane-only", "C-SPC x 1", "keep only focused pane", "pane"],
   ["Split below", "pane-split-below", "C-SPC x 2", "show terminal below", "pane"],
   ["Split right", "pane-split-right", "C-SPC x 3", "show project pane to the side", "pane"],
   ["Mark whole buffer", "mark-whole", "C-SPC x h", "select all", "edit"],
   ["Undo", "undo", "C-SPC x u", "undo edit", "edit"],
   ["Quit", "quit", "C-SPC x q", "ask before quitting", "ui"],
   ["Set mark", "set-mark", "C-Shift-SPC", "start an expanding region; use C-SPC e q to clear", "edit"],
   ["Set mark", "set-mark", "C-@", "start an expanding region", "edit"],
   ["Set mark", "set-mark", "C-SPC e m", "set region anchor at cursor", "edit"],
   ["Exchange point and mark", "exchange-mark", "C-SPC e x", "swap region anchor and cursor", "edit"],
   ["Exchange point and mark", "exchange-mark", "C-SPC x x", "swap region anchor and cursor", "edit"],
   ["Cut region", "cut", "C-SPC e k", "cut selected region to clipboard", "edit"],
   ["Yank", "paste", "C-SPC e y", "paste clipboard at cursor", "edit"],
   ["Kill next word", "kill-next-word", "M-d", "cut the word ahead of the cursor", "edit"],
   ["Kill next word", "kill-next-word", "C-SPC e d", "cut the next word", "edit"],
   ["Kill previous word", "kill-prev-word", "M-BACKSPACE", "cut the word behind the cursor", "edit"],
   ["Kill previous word", "kill-prev-word", "C-SPC e BACKSPACE", "cut the previous word", "edit"],
   ["Keyboard quit", "cancel", "C-SPC e q", "cancel selection/region", "edit"],
   ["Keyboard quit", "cancel", "C-M-g", "clear pending selection or chord", "edit"],
   ["Delete character", "delete-char", "C-d", "delete character at point", "edit"],
   ["Search backward", "find-prev", "C-r", "previous search match", "search"],
   ["Query replace", "replace", "M-%", "open replacement tools", "search"],
   ["Buffer start", "buffer-start", "M-<", "jump to start of buffer", "cursor"],
   ["Buffer end", "buffer-end", "M->", "jump to end of buffer", "cursor"],
   ["Scroll up", "page-up", "M-v", "move up one screen", "cursor"],
   ["Redo", "redo", "C-M-_", "redo last edit", "edit"],
]

;; Help belongs to the same leader on every platform and in every buffer.
def _COMMON_COMMANDS = [
   ["Describe key", "describe-key", "C-SPC h k", "show what the next chord runs", "help"],
   ["Describe bindings", "describe-bindings", "C-SPC h b", "search active bindings and aliases without executing them", "help"],
   ["Describe command", "describe-bindings", "C-SPC h f", "search commands by name", "help"],
   ["Describe command", "describe-bindings", "C-SPC h x", "search commands by name", "help"],
   ["Help keys", "describe-prefix", "C-SPC h h", "show help chords", "help"],
   ["Show commands and keys", "describe-bindings", "F1", "search keyboard shortcuts and command descriptions", "help"],
   ["Toggle key display", "toggle-show-keys", "C-SPC h s", "show or hide recently used keys", "help"],
]

;; Profile state lives in one dict: module-level `mut` scalars and lists
;; written from these functions read back stale from importing modules.
mut _KM = {"name": "", "built": "", "rows": []}

;; User rebinding: [chord, id] pairs applied on top of the active profile.
;; An empty id unbinds the chord.
mut _USER_BINDS = []
mut _USER_LOADED = false

fn keymap_names() list { ["unified"] }

fn keymap() str {
   "Returns the single modern/Emacs-inspired keymap. Old profile settings no longer change shortcuts."
   if to_str(_KM.get("name", "")) == "" {
      _KM = _KM.set("name", "unified")
   }
   "unified"
}

fn set_keymap(str name) bool {
   "Legacy default/emacs names are accepted but resolve to the same unified bindings."
   if name != "default" && name != "emacs" && name != "unified" { return false }
   _KM = _KM.set("name", "unified")
   _KM = _KM.set("built", "")
   true
}

fn _user_chord(str chord) bool {
   mut i = 0
   while i < _USER_BINDS.len {
      if to_str(_USER_BINDS.get(i).get(0, "")) == chord { return true }
      i += 1
   }
   false
}

fn _template_row(str id) list {
   ;; A user binding reuses the name/description/tag of the command it names.
   mut i = 0
   while i < _COMMANDS.len {
      def row = _COMMANDS.get(i)
      if row_id(row) == id { return row }
      i += 1
   }
   mut j = 0
   while j < _INSPIRED_COMMANDS.len {
      def row = _INSPIRED_COMMANDS.get(j)
      if row_id(row) == id { return row }
      j += 1
   }
   mut c = 0
   while c < _COMMON_COMMANDS.len {
      def row = _COMMON_COMMANDS.get(c)
      if row_id(row) == id { return row }
      c += 1
   }
   []
}

fn parse_bindings(str text) list {
   "Parses `chord = command-id` or `chord when predicate = command-id` lines. `#` starts a comment and an unconditional empty command unbinds."
   mut out = []
   def lines = str.split(text, "\n")
   mut i = 0
   while i < lines.len {
      mut line = str.strip(to_str(lines.get(i)))
      i += 1
      if line.len == 0 || str.startswith(line, "#") { continue }
      def eq = str.find(line, "=")
      if eq <= 0 { continue }
      def lhs = str.strip(str.str_slice(line, 0, eq))
      def id = str.strip(str.str_slice(line, eq + 1, line.len))
      def at = str.find(lhs, " when ")
      def chord = at < 0 ? lhs : str.strip(str.str_slice(lhs, 0, at))
      if chord.len == 0 { continue }
      if at < 0 { out = out.append([chord, id]) }
      else {
         def predicate = str.strip(str.str_slice(lhs, at + 6, lhs.len))
         if id.len > 0 && _predicate_terms(predicate).len > 0 { out = out.append([chord, id, predicate]) }
      }
   }
   out
}

fn load_bindings_file(str path) int {
   "Loads user bindings from `path`; returns how many were applied, or -1 if the file cannot be read."
   mut text = ""
   mut ok = false
   match file_read(path) {
      ok(v) -> { text = v ok = true }
      err(e) -> { ok = false }
   }
   if !ok { return -1 }
   def pairs = parse_bindings(text)
   mut n = 0
   mut i = 0
   while i < pairs.len {
      def pr = pairs.get(i)
      def id = to_str(pr.get(1, ""))
      if rebind(to_str(pr.get(0, "")), id, to_str(pr.get(2, ""))) { n += 1 }
      i += 1
   }
   n
}

fn _ensure_user_bindings() {
   if _USER_LOADED { return }
   _USER_LOADED = true
   def path = env("NY_EDITOR_KEYS")
   if path && to_str(path).len > 0 { load_bindings_file(to_str(path)) }
}

fn _predicate_terms(str expression) list {
   mut clauses = []
   for clause in str.split(expression, "||") {
      mut terms = []
      for raw in str.split(to_str(clause), "&&") {
         def term = str.strip(to_str(raw))
         def negative = str.startswith(term, "!")
         def name = negative ? str.strip(str.str_slice(term, 1, term.len)) : term
         if name.len == 0 { return [] }
         mut int i = 0
         while i < name.len {
            def int c = load8(name, i) & 255
            if !((c >= 97 && c <= 122) || c == 95 || (i > 0 && c >= 48 && c <= 57)) { return [] }
            i += 1
         }
         terms = terms.append([name, !negative])
      }
      if terms.len == 0 { return [] }
      clauses = clauses.append(terms)
   }
   clauses
}

mut list _CONTEXT_BINDS = []

fn has_context_bindings() bool {
   _ensure_user_bindings()
   _CONTEXT_BINDS.len > 0
}

fn _predicate_matches(list clauses, dict context) bool {
   mut int i = 0
   while i < clauses.len {
      def clause = clauses.get(i, [])
      mut matches = true
      mut int j = 0
      while j < clause.len {
         def term = clause.get(j, [])
         if bool(context.get(term.get(0), false)) != bool(term.get(1)) { matches = false break }
         j += 1
      }
      if matches { return true }
      i += 1
   }
   false
}

fn rebind(str chord, str id, str predicate="") bool {
   "Binds a chord to a registered action. Optional predicates use flags, !, &&, and ||; && binds tighter. The latest matching conditional binding wins, otherwise the active profile applies. An empty id unbinds an unconditional key."
   if chord.len <= 0 { return false }
   if id.len > 0 && _template_row(id).len == 0 { return false }
   if predicate.len > 0 {
      def terms = _predicate_terms(predicate)
      if id.len == 0 || terms.len == 0 { return false }
      def t = _template_row(id)
      _CONTEXT_BINDS = _CONTEXT_BINDS.append([[t.get(0), id, chord, t.get(3), t.get(4)], terms])
      return true
   }
   mut next = []
   mut i = 0
   while i < _USER_BINDS.len {
      def pr = _USER_BINDS.get(i)
      if to_str(pr.get(0, "")) != chord { next = next.append(pr) }
      i += 1
   }
   _USER_BINDS = next.append([chord, id])
   _KM = _KM.set("built", "")
   true
}

fn unbind(str chord) bool { rebind(chord, "") }

fn user_bindings() list { _USER_BINDS }

fn _build_rows() list {
   _ensure_user_bindings()
   mut out = []
   ;; User bindings first, so they win over the profile's rows.
   mut u = 0
   while u < _USER_BINDS.len {
      def pr = _USER_BINDS.get(u)
      def id = to_str(pr.get(1, ""))
      if id.len > 0 {
         def t = _template_row(id)
         out = out.append([to_str(t.get(0, id)), id, to_str(pr.get(0, "")), to_str(t.get(3, "")), to_str(t.get(4, "user"))])
      }
      u += 1
   }
   mut j = 0
   while j < _COMMANDS.len {
      def row = _COMMANDS.get(j)
      def chord = row_key(row)
      if !_user_chord(chord) { out = out.append(row) }
      j += 1
   }
   j = 0
   while j < _INSPIRED_COMMANDS.len {
      def row = _INSPIRED_COMMANDS.get(j)
      if !_user_chord(row_key(row)) { out = out.append(row) }
      j += 1
   }
   mut c = 0
   while c < _COMMON_COMMANDS.len {
      def row = _COMMON_COMMANDS.get(c)
      def chord = row_key(row)
      if !_user_chord(chord) { out = out.append([row.get(0, ""), row.get(1, ""), chord, row.get(3, ""), row.get(4, "")]) }
      c += 1
   }
   out
}

;; Returns the result of the `commands` operation.
fn commands() list { all_commands() }

;; Returns the result of the `all_commands` operation.
fn all_commands() list {
   def k = keymap()
   if to_str(_KM.get("built", "")) != k {
      _KM = _KM.set("rows", _build_rows())
      _KM = _KM.set("built", k)
   }
   _KM.get("rows", [])
}

fn _active_commands(any context) list {
   "Returns bindings applicable to a context, with conditional chords taking precedence."
   def rows = all_commands()
   if !is_dict(context) || _CONTEXT_BINDS.len <= 0 { return rows }
   mut selected = []
   mut seen = nil
   mut int i = _CONTEXT_BINDS.len - 1
   while i >= 0 {
      def binding = _CONTEXT_BINDS.get(i)
      def row = binding.get(0)
      def chord = row_key(row)
      if _predicate_matches(binding.get(1), context) {
         if is_nil(seen) { seen = dict(8) }
         if !seen.contains(chord) {
            selected = selected.append(row)
            seen[chord] = true
         }
      }
      i -= 1
   }
   if is_nil(seen) { return rows }
   for row in rows { if !seen.contains(row_key(row)) { selected = selected.append(row) } }
   selected
}

fn _context_row(str chord, any context) any {
   if !is_dict(context) { return nil }
   mut int i = _CONTEXT_BINDS.len - 1
   while i >= 0 {
      def binding = _CONTEXT_BINDS.get(i)
      def row = binding.get(0)
      if row_key(row) == chord && _predicate_matches(binding.get(1), context) { return row }
      i -= 1
   }
   nil
}

fn has_chord_prefix(str chord, any context=nil) bool {
   "Whether this context has an active longer binding. An exact conditional binding takes precedence over a profile prefix."
   def rows = all_commands()
   def prefix = chord + " "
   if is_dict(context) {
      if !is_nil(_context_row(chord, context)) { return false }
      for binding in _CONTEXT_BINDS {
         if str.startswith(row_key(binding.get(0)), prefix) && _predicate_matches(binding.get(1), context) { return true }
      }
   }
   for row in rows { if str.startswith(row_key(row), prefix) { return true } }
   false
}

fn bindings_for(str id) list {
   "Returns every chord bound to command `id` in the active keymap."
   mut out = []
   def rows = all_commands()
   mut i = 0
   while i < rows.len {
      def row = rows.get(i)
      if row_id(row) == id { out = out.append(row_key(row)) }
      i += 1
   }
   out
}

fn describe_chord(str chord, any context=nil) str {
   "Returns a help line for `chord`: the command it runs and its description."
   def rows = all_commands()
   def override = _context_row(chord, context)
   if is_list(override) { return _describe_binding(chord, override) }
   mut i = 0
   while i < rows.len {
      def row = rows.get(i)
      if row_key(row) == chord {
         return _describe_binding(chord, row)
      }
      i += 1
   }
   chord + " is not bound"
}

fn _describe_binding(str chord, list row) str {
   chord + " runs " + row_id(row) + " (" + to_str(row.get(0, "")) + "): " + to_str(row.get(3, ""))
}

fn row_id(any row) str { to_str(row.get(1, "")) }

fn row_key(any row) str { to_str(row.get(2, "")) }

fn row_tag(any row) str { to_str(row.get(4, "")) }

;; Returns the result of the `config` operation.
fn config() dict {
   {"file": true, "diff": true, "run": true, "debug": true, "project": true, "ui": true, "edit": true, "buffer": true, "cursor": true, "search": true, "pane": true, "toggle": true, "terminal": true, "lsp": true}
}

;; Returns true when is enabled.
fn is_enabled(dict cfg, any row) bool {
   cfg.get(row_tag(row), true)
}

;; Updates the enabled and returns the resulting state.
fn set_enabled(dict cfg, str tag, bool on) dict {
   cfg[tag] = on
   cfg
}

;; Returns the result of the `toggle` operation.
fn toggle(dict cfg, str tag) dict {
   set_enabled(cfg, tag, !bool(cfg.get(tag, true)))
}

;; Returns the result of the `enabled` operation.
fn enabled(dict cfg=config()) list {
   mut out = []
   def rows = all_commands()
   mut i = 0
   while i < rows.len {
      def row = rows.get(i)
      if is_enabled(cfg, row) { out = out.append(row) }
      i += 1
   }
   out
}

;; Returns the result of the `with_tag` operation.
fn with_tag(str tag, dict cfg=config()) list {
   mut out = []
   def rows = enabled(cfg)
   mut i = 0
   while i < rows.len {
      def row = rows.get(i)
      if row_tag(row) == tag { out = out.append(row) }
      i += 1
   }
   out
}

;; Returns the result of the `toggles` operation.
fn toggles(dict cfg=config()) list {
   with_tag("toggle", cfg)
}

;; Returns the result of the `by_id` operation.
fn by_id(str id) list {
   def rows = commands()
   mut i = 0
   while i < rows.len {
      def row = rows.get(i)
      if row_id(row) == id { return row }
      i += 1
   }
   []
}

;; Returns true when has id.
fn has_id(str id) bool { by_id(id).len > 0 }

;; Returns the result of the `id_for_chord` operation.
fn id_for_chord(str chord, any context=nil) str {
   def rows = all_commands()
   def override = _context_row(chord, context)
   if is_list(override) { return row_id(override) }
   mut i = 0
   while i < rows.len {
      def row = rows.get(i)
      if row_key(row) == chord { return row_id(row) }
      i += 1
   }
   ""
}

fn _suffix_head(str suffix) str {
   def pos = str.find(suffix, " ")
   pos < 0 ? suffix : str.str_slice(suffix, 0, pos)
}

fn _group_label(str head) str {
   if head == "SPC" { return "command palette" }
   if head == "f" { return "files" }
   if head == "b" { return "buffers and pages" }
   if head == "d" { return "debug and diff" }
   if head == "r" { return "run and check" }
   if head == "g" { return "project refresh" }
   if head == "y" { return "copy helpers" }
   if head == "e" { return "editing tools" }
   if head == "s" { return "search" }
   if head == "t" { return "toggles and terminal" }
   if head == "w" { return "windows and panes" }
   if head == "m" { return "movement" }
   if head == "l" { return "language server" }
   if head == "h" { return "help" }
   if head == "v" { return "view and folds" }
   if head == "x" { return "buffers, files and windows" }
   head
}

fn help_rows(any context=nil) list {
   "Every effective binding, including aliases. This is a read-only help source, not a command list."
   def rows=_active_commands(context)
   mut out=[]
   for row in rows {
      def binding=row_key(row)
      def id=row_id(row)
      ;; Do not advertise overridden or empty bindings as runnable shortcuts.
      if binding!="" && id_for_chord(binding,context)==id {
         out=out.append([to_str(row.get(0,"")),"help:"+binding,binding,to_str(row.get(3,"")),row_tag(row)])
      }
   }
   out
}

;; Finds the key and returns the matching result.
fn which_key(str prefix, any context=nil) list {
   def p = str.strip(prefix)
   def pre = p + " "
   mut out = []
   mut seen = dict(32)
   mut i = 0
   def rows = _active_commands(context)
   while i < rows.len {
      def row = rows.get(i)
      def key = row_key(row)
      if str.startswith(key, pre) {
         def suffix = str.str_slice(key, pre.len, key.len)
         def head = _suffix_head(suffix)
         if head.len > 0 && seen.contains(head) {
            ;; A group states its size; the key column already says how to open it.
            def group=out[int(seen[head])]
            if group[2]=="prefix" {
               group[4]=int(group[4])+1
               group[3]=to_str(group[4])+" commands"
            }
         } elif head.len > 0 {
            seen[head] = out.len
            if suffix==head {
               out=out.append([head,to_str(row.get(0,"")),row_tag(row),to_str(row.get(3,""))])
            } else {
               out=out.append([head,_group_label(head),"prefix","1 command",1])
            }
         }
      }
      i += 1
   }
   out
}

#main {
   assert(keymap() == "unified" && keymap_names() == ["unified"], "single unified keymap")
   assert(id_for_chord("C-SPC f s") == "save" && id_for_chord("C-c") == "copy" && id_for_chord("C-x") == "cut" && id_for_chord("C-y") == "redo" && by_id("lsp-status").len > 0, "modern keys remain stable")
   mut cfg = config()
   cfg = set_enabled(cfg, "lsp", false)
   assert(which_key("C-SPC").len > 0 && with_tag("lsp", cfg).len == 0 && toggles().len > 0, "editor which-key")
   assert(id_for_chord("C-SPC x b") == "switch-buffer" && id_for_chord("C-SPC x s") == "save" && id_for_chord("C-SPC h k") == "describe-key", "inspired commands accessible without profile")
   assert(id_for_chord("C-Shift-SPC") == "set-mark" && id_for_chord("C-SPC e x") == "exchange-mark", "transient mark in unified map")
   assert(which_key("C-SPC x").len >= 10 && which_key("C-SPC h").len >= 4, "Emacs-inspired groups are discoverable")
   assert(set_keymap("emacs") && keymap() == "unified" && id_for_chord("C-x") == "cut", "legacy Emacs setting does not steal desktop keys")
   assert(set_keymap("default") && keymap() == "unified", "legacy default setting also resolves to unified")
   assert(!set_keymap("vim"), "unknown keymap rejected")
}
