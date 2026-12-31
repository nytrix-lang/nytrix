;; Two Manager workspaces. Files owns storage; System owns host monitoring.
module core.os.render.viewer.apps.files.routes(FILES, SYSTEM, SECTION_PROCESSES, SECTION_PERFORMANCE, SECTION_NETWORK, LABELS, ICONS, SECTIONS, page_for)
use core

def int FILES=0
def int SYSTEM=1
def int SECTION_PROCESSES=0
def int SECTION_PERFORMANCE=1
def int SECTION_NETWORK=2
def LABELS=["Files","System"]
def ICONS=["view_files","view_system"]
def SECTIONS=["Processes","Performance","Network"]

fn page_for(str command) int {
   command=="system" || command=="gtop" ? SYSTEM : FILES
}
