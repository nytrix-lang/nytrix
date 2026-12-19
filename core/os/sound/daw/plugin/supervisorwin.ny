;; Win64 scanner/renderer supervision. A job owns the child before it runs;
;; inherited handles are restricted to its stdin and combined output.
module core.os.sound.daw.plugin.supervisorwin(executable,capture,fingerprint,stage,publish,replace,remove_stage)
use core
use core.os.path as path
use core.os.prim as os
use core.str as str

#windows {
   #link "kernel32"
   extern "" {
      fn MultiByteToWideChar(u32 cp,u32 flags,ptr input,i32 size,ptr output,i32 count) i32
      fn WideCharToMultiByte(u32 cp,u32 flags,ptr input,i32 size,ptr output,i32 count,ptr default_char,ptr used_default) i32
      fn GetModuleFileNameW(ptr module_handle,ptr filename,u32 size) u32
      fn CreatePipe(ptr read_handle,ptr write_handle,ptr security,u32 size) i32
      fn SetHandleInformation(ptr handle,u32 mask,u32 flags) i32
      fn CloseHandle(ptr handle) i32
      fn InitializeProcThreadAttributeList(ptr attrs,u32 count,u32 flags,ptr size) i32
      fn UpdateProcThreadAttribute(ptr attrs,u32 flags,u64 attr,ptr value,u64 size,ptr previous,ptr returned_size) i32
      fn DeleteProcThreadAttributeList(ptr attrs)
      fn CreateProcessW(ptr app,ptr command,ptr process_attrs,ptr thread_attrs,i32 inherit,u32 flags,ptr env,ptr cwd,ptr startup,ptr info) i32
      fn CreateJobObjectW(ptr attrs,ptr name) ptr
      fn SetInformationJobObject(ptr job,i32 kind,ptr data,u32 size) i32
      fn QueryInformationJobObject(ptr job,i32 kind,ptr data,u32 size,ptr returned) i32
      fn AssignProcessToJobObject(ptr job,ptr process) i32
      fn TerminateJobObject(ptr job,u32 code) i32
      fn TerminateProcess(ptr process,u32 code) i32
      fn ResumeThread(ptr thread) u32
      fn WaitForSingleObject(ptr handle,u32 timeout) u32
      fn GetExitCodeProcess(ptr process,ptr code) i32
      fn PeekNamedPipe(ptr handle,ptr data,u32 size,ptr read,ptr available,ptr remaining) i32
      fn ReadFile(ptr handle,ptr data,u32 size,ptr read,ptr overlapped) i32
      fn WriteFile(ptr handle,ptr data,u32 size,ptr written,ptr overlapped) i32
      fn GetLastError() u32
      fn GetTickCount64() u64
      fn Sleep(u32 ms)
      fn CreateFileW(ptr name,u32 access,u32 share,ptr attrs,u32 disposition,u32 flags,ptr template_file) ptr
      fn GetFileInformationByHandle(ptr handle,ptr info) i32
      fn GetFileInformationByHandleEx(ptr handle,i32 kind,ptr info,u32 size) i32
      fn CreateDirectoryW(ptr name,ptr security) i32
      fn RemoveDirectoryW(ptr name) i32
      fn CreateHardLinkW(ptr new_name,ptr old_name,ptr security) i32
      fn MoveFileExW(ptr old_name,ptr new_name,u32 flags) i32
      fn DeleteFileW(ptr name) i32
      fn GetFileAttributesW(ptr name) u32
   }

   fn _wide(str text) ptr {
      if str.find(text,"\0")>=0 { return 0 }
      def int n=MultiByteToWideChar(65001,8,cstr(text),-1,0,0)
      if n<=0 || n>32767 { return 0 }
      def ptr out=zalloc(n*2)
      if !out { return 0 }
      if MultiByteToWideChar(65001,8,cstr(text),-1,out,n)!=n { free(out) return 0 }
      out
   }

   fn _utf8(ptr wide,int n) str {
      def int size=WideCharToMultiByte(65001,0,wide,n,0,0,0,0)
      if size<=0 { return "" }
      def ptr out=zalloc(size+1)
      if !out { return "" }
      if WideCharToMultiByte(65001,0,wide,n,out,size,0,0)!=size { free(out) return "" }
      __init_str_raw(out,size)
   }

   ;; Windows CRT argv quoting: backslashes immediately before a quote or
   ;; the final delimiter must be doubled. No shell is involved.
   fn _quote(str arg) str {
      mut str quoted="\""
      mut int slashes=0
      for i in range(arg.len) {
         def int c=load8(arg,i)
         if c==92 { slashes+=1 continue }
         if c==34 { slashes=slashes*2+1 }
         for j in range(slashes) { quoted+="\\" }
         slashes=0
         quoted+=slice(arg,i,i+1)
      }
      for j in range(slashes*2) { quoted+="\\" }
      quoted+"\""
   }

   fn _capture_result(int code,str output="") dict {
      {"code":code,"stdout":output}
   }

   fn _drain(ptr pipe,ptr child,ptr job,int seconds,int limit) dict {
      def ptr bytes=zalloc(limit+1)
      def ptr info=zalloc(64)
      if !bytes || !info {
         if bytes { free(bytes) }
         if info { free(info) }
         return _capture_result(125)
      }
      defer { free(bytes) free(info) }
      def int deadline=int(GetTickCount64())+seconds*1000
      mut int count=0
      mut int code=125
      mut bool ended=false, eof=false
      while true {
         if int(GetTickCount64())>=deadline { code=124 break }
         if !eof {
            if PeekNamedPipe(pipe,0,0,0,info,0)==0 {
               if GetLastError()!=109 { break }
               eof=true
            } else {
               def int available=load32(info)
               if available>limit-count { code=126 break }
               if available>0 {
                  if ReadFile(pipe,ptr_add(bytes,count),available,info,0)==0 { break }
                  def int got=load32(info)
                  if got<=0 || got>available { break }
                  count+=got
               }
            }
         }
         if !ended {
            def int status=WaitForSingleObject(child,0)
            if status==0 {
               if GetExitCodeProcess(child,info)==0 { break }
               code=int(load32(info))
               ended=true
               ;; The root can exit while descendants retain its output or
               ;; write the staged WAV. Tear down the whole job before reply.
               if TerminateJobObject(job,125)==0 { code=125 break }
            } elif status!=258 { break }
         }
         if ended && eof { break }
         Sleep(2)
      }
      if !ended || !eof || code!=0 { _=TerminateJobObject(job,125) }
      ;; Do not publish a file while a descendant can still modify it.
      def int cleanup_deadline=int(GetTickCount64())+2000
      mut bool clean=false
      while int(GetTickCount64())<cleanup_deadline {
         if QueryInformationJobObject(job,1,info,48,0)==0 { break }
         if load32(info,40)==0 { clean=true break }
         Sleep(2)
      }
      if !clean { return _capture_result(125) }
      if count==0 { return _capture_result(code) }
      def ptr result=zalloc(count+1)
      if !result { return _capture_result(125) }
      memcpy(result,bytes,count)
      _capture_result(code,__init_str_raw(result,count))
   }

   fn _capture(list argv,int seconds,int limit) dict {
      if argv.len<1 || seconds<1 || seconds>600 || limit<1 || limit>1048576 { return _capture_result(125) }
      def str app=to_str(argv[0])
      if !path.is_abs(app) { return _capture_result(125) }
      mut str cmd=""
      for arg in argv {
         if !is_str(arg) || str.find(arg,"\0")>=0 || arg.len>32766 { return _capture_result(125) }
         if cmd!="" { cmd+=" " }
         cmd+=_quote(arg)
         if cmd.len>32766 { return _capture_result(125) }
      }
      def ptr application=_wide(app), command=_wide(cmd)
      ;; 64-bit STARTUPINFOEXW (112), PROCESS_INFORMATION (24),
      ;; SECURITY_ATTRIBUTES (24), and job extended limits (144).
      def ptr b=zalloc(384)
      defer { if application { free(application) } if command { free(command) } if b { free(b) } }
      if !application || !command || !b { return _capture_result(125) }
      def ptr job=CreateJobObjectW(0,0)
      if !job { return _capture_result(125) }
      defer { _=CloseHandle(job) }
      store32(b,0x2000,16) ;; JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
      if SetInformationJobObject(job,9,b,144)==0 { return _capture_result(125) }
      def ptr sa=ptr_add(b,144)
      store32(sa,24)
      store32(sa,1,16)
      def ptr handles=ptr_add(b,168)
      if CreatePipe(handles,ptr_add(handles,8),sa,0)==0 { return _capture_result(125) }
      def ptr read_out=load64(handles), write_out=load64(handles,8)
      defer { _=CloseHandle(read_out) }
      mut bool write_open=true
      defer { if write_open { _=CloseHandle(write_out) } }
      if SetHandleInformation(read_out,1,0)==0 { return _capture_result(125) }
      if CreatePipe(ptr_add(handles,16),ptr_add(handles,24),sa,0)==0 { return _capture_result(125) }
      def ptr read_in=load64(handles,16), write_in=load64(handles,24)
      _=CloseHandle(write_in) ;; child stdin EOF
      mut bool input_open=true
      defer { if input_open { _=CloseHandle(read_in) } }
      store64(handles,write_out,0)
      store64(handles,read_in,8)
      def ptr size=ptr_add(b,200)
      _=InitializeProcThreadAttributeList(0,1,0,size)
      def int attr_size=load64(size)
      if attr_size<=0 || attr_size>1048576 { return _capture_result(125) }
      def ptr attrs=zalloc(attr_size)
      if !attrs { return _capture_result(125) }
      defer { free(attrs) }
      if InitializeProcThreadAttributeList(attrs,1,0,size)==0 { return _capture_result(125) }
      defer { DeleteProcThreadAttributeList(attrs) }
      if UpdateProcThreadAttribute(attrs,0,0x20002,handles,16,0,0)==0 { return _capture_result(125) }
      def ptr startup=ptr_add(b,208), info=ptr_add(b,320)
      store32(startup,112)
      store32(startup,0x100,60) ;; STARTF_USESTDHANDLES
      store64(startup,read_in,80)
      store64(startup,write_out,88)
      store64(startup,write_out,96)
      store64(startup,attrs,104)
      ;; EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED | CREATE_NO_WINDOW
      if CreateProcessW(application,command,0,0,1,0x08080004,0,0,startup,info)==0 { return _capture_result(125) }
      def ptr child=load64(info), thread=load64(info,8)
      defer { _=CloseHandle(thread) _=CloseHandle(child) }
      _=CloseHandle(write_out) write_open=false
      _=CloseHandle(read_in) input_open=false
      if AssignProcessToJobObject(job,child)==0 {
         _=TerminateProcess(child,125)
         _=WaitForSingleObject(child,2000)
         return _capture_result(125)
      }
      if ResumeThread(thread)!=1 {
         _=TerminateJobObject(job,125)
         _=WaitForSingleObject(child,2000)
         return _capture_result(125)
      }
      _drain(read_out,child,job,seconds,limit)
   }
} #endif

fn executable() str {
   #windows {
      def ptr buf=zalloc(65536)
      if !buf { return "" }
      defer { free(buf) }
      def int n=GetModuleFileNameW(0,buf,32768)
      if n<=0 || n>=32768 { return "" }
      return _utf8(buf,n)
   } #endif
   ""
}

fn capture(list argv,int seconds,int limit) dict {
   #windows { return _capture(argv,seconds,limit) } #endif
   {"code":125,"stdout":""}
}

fn fingerprint(str file) str {
   #windows {
      def ptr name=_wide(file)
      if !name { return "" }
      defer { free(name) }
      def ptr h=CreateFileW(name,0x80,7,0,3,128,0)
      if !h || int(h)==-1 { return "" }
      defer { _=CloseHandle(h) }
      def ptr b=zalloc(96)
      if !b { return "" }
      defer { free(b) }
      if GetFileInformationByHandle(h,b)==0 || GetFileInformationByHandleEx(h,0,ptr_add(b,56),40)==0 { return "" }
      mut str key="win:"
      ;; Volume, file size, file index, modification and change time.
      for off in [28,32,36,44,48,72,76,80,84] { key+=to_str(load32(b,off))+":" }
      return key
   } #endif
   ""
}

fn stage(str prefix) str {
   #windows {
      for i in range(32) {
         def str dir=prefix+to_str(os.pid())+"-"+to_str(GetTickCount64())+"-"+to_str(i)
         def ptr name=_wide(dir)
         if !name { return "" }
         def bool ok=CreateDirectoryW(name,0)!=0
         free(name)
         if ok { return dir }
         if GetLastError()!=183 { return "" }
      }
   } #endif
   ""
}

fn publish(str from,str to) bool {
   #windows {
      def ptr src=_wide(from), dst=_wide(to)
      defer { if src { free(src) } if dst { free(dst) } }
      if !src || !dst { return false }
      def int attrs=GetFileAttributesW(src)
      if attrs==4294967295 || (attrs&0x410)!=0 { return false } ;; directory/reparse point
      return CreateHardLinkW(dst,src,0)!=0
   } #endif
   false
}

fn replace(str file,str contents) {
   #windows {
      def str dir=stage(file+".ny-cache-")
      if dir=="" { return }
      def str tmp=path.join(dir,"cache")
      defer { remove_stage(dir,tmp) }
      def ptr src=_wide(tmp), dst=_wide(file)
      defer { if src { free(src) } if dst { free(dst) } }
      if !src || !dst { return }
      def ptr h=CreateFileW(src,0x40000000,0,0,1,128,0)
      if !h || int(h)==-1 { return }
      def ptr done=zalloc(4)
      mut bool ok=false
      if done {
         ok=WriteFile(h,cstr(contents),contents.len,done,0)!=0 && load32(done)==contents.len
         free(done)
      }
      if CloseHandle(h)!=0 && ok { _=MoveFileExW(src,dst,1) }
   } #endif
}

fn remove_stage(str dir,str file) {
   #windows {
      def ptr item=_wide(file), folder=_wide(dir)
      if item { _=DeleteFileW(item) free(item) }
      if folder { _=RemoveDirectoryW(folder) free(folder) }
   } #endif
}
