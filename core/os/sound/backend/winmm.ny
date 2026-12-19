;; Keywords: sound backend winmm os
;; WinMM sound backend for Windows audio playback.
;; References:
;; - core.os.sound.backend
;; - core.os
module core.os.sound.backend.winmm(is_available, init, shutdown, stream_open, stream_start, stream_stop, write)
use core
use core.dict
use core.os
use core.os.time
use core.os.sound.backend.shared as backend_shared
use core.common as common

#windows {
   #link "winmm"
   #include <windows.h>
   #include <mmsystem.h>
   extern "" {
      fn waveOutOpen(ptr _phwo, u32 _uDeviceID, ptr _pwfx, ptr _dwCallback, ptr _dwInstance, u32 _fdwOpen) u32
      fn waveOutClose(ptr _hwo) u32
      fn waveOutPrepareHeader(ptr _hwo, ptr _pwh, u32 _cbwh) u32
      fn waveOutUnprepareHeader(ptr _hwo, ptr _pwh, u32 _cbwh) u32
      fn waveOutWrite(ptr _hwo, ptr _pwh, u32 _cbwh) u32
      fn waveOutReset(ptr _hwo) u32
   }
} #endif
def WAVE_FORMAT_PCM = 1
def WAVE_FORMAT_IEEE_FLOAT = 3
def MMSYSERR_NOERROR = 0
def CALLBACK_NULL = 0

fn is_available() bool {
   "Returns whether the WinMM backend is available on this host."
   #windows {
      true
   } #else {
      false
   } #endif
}

fn init(any ctx) any {
   "Registers the WinMM backend in the shared audio context."
   backend_shared.init_output_device(ctx, is_available(), "Windows Multimedia", "winmm")
}

fn shutdown(any ctx) any { "Shuts down WinMM backend state stored in `ctx`." }

fn stream_open(any stream) any {
   #windows {
      "Opens a WinMM playback stream for the provided stream dictionary."
      if !is_available() { return false }
      def int format = int(stream.get("format",0))
      def int sample_rate = int(stream.get("sample_rate",0))
      def int channels = int(stream.get("channels",0))
      if (format!=1 && format!=2) || sample_rate<8000 || sample_rate>192000 || channels<1 || channels>2 { return false }
      def ptr hWaveOut = zalloc(8)
      if !hWaveOut { return false }
      def ptr wfx = zalloc(18)
      if !wfx {
         free(hWaveOut)
         return false
      }
      def int bits_per_sample = (format == 2) ? 32 : 16
      store16(wfx, format==2 ? WAVE_FORMAT_IEEE_FLOAT : WAVE_FORMAT_PCM, 0)
      store16(wfx, channels, 2)
      store32(wfx, sample_rate, 4)
      store32(wfx, sample_rate * channels * (bits_per_sample / 8), 8)
      store16(wfx, channels * (bits_per_sample / 8), 12)
      store16(wfx, bits_per_sample, 14)
      store16(wfx, 0, 16)
      if common.env_enabled("NY_AUDIO_DEBUG") { print("WinMM format",load16(wfx,0),load16(wfx,2),load32(wfx,4),load32(wfx,8),load16(wfx,12),load16(wfx,14)) }
      def u32 res = waveOutOpen(hWaveOut, 0xffffffff, wfx, 0, 0, CALLBACK_NULL)
      free(wfx)
      if res != MMSYSERR_NOERROR || !load64(hWaveOut,0) {
         if common.env_enabled("NY_AUDIO_DEBUG") { print("WinMM waveOutOpen failed",res,load64(hWaveOut,0)) }
         free(hWaveOut)
         return false
      }
      def ptr handle = load64(hWaveOut, 0)
      free(hWaveOut)
      stream = stream.set("handle", handle)
      stream = stream.set("bits_per_sample", bits_per_sample)
      stream
   } #else { return false } #endif
}

fn stream_start(any stream) bool {
   "WinMM streams begin playback immediately after the first write."
   is_available() && bool(stream.get("handle",0))
}

fn stream_stop(any stream) bool {
   #windows {
      "Stops and closes a WinMM playback stream."
      def ptr handle = stream.get("handle",0)
      if handle {
         if waveOutReset(handle)!=MMSYSERR_NOERROR { return false }
         if waveOutClose(handle)!=MMSYSERR_NOERROR { return false }
      }
      stream = stream.set("handle", 0)
      true
   } #else { return false } #endif
}

fn write(ptr h, ptr buf, int bytes) bool {
   #windows {
      "Writes `bytes` of PCM data to a WinMM output stream."
      if !is_available() || !h || bytes<0 || (bytes>0 && !buf) || bytes>16777216 { return false }
      if bytes == 0 { return true }
      ;; WAVEHDR has two pointer-sized reserved fields after dwLoops on Win64.
      ;; Own a private copy until the driver returns/unprepares the header.
      def hdr_size = 48
      def ptr hdr = malloc(hdr_size+bytes)
      if !hdr { return false }
      memset(hdr, 0, hdr_size)
      def ptr owned=ptr_add(hdr,hdr_size)
      memcpy(owned,buf,bytes)
      store64(hdr, owned, 0)
      store32(hdr, bytes, 8)
      if waveOutPrepareHeader(h, hdr, hdr_size) != MMSYSERR_NOERROR {
         free(hdr)
         return false
      }
      if waveOutWrite(h, hdr, hdr_size) != MMSYSERR_NOERROR {
         if waveOutUnprepareHeader(h, hdr, hdr_size)==MMSYSERR_NOERROR { free(hdr) }
         return false
      }
      ;; Bound an unresponsive device. Never free driver-owned memory on error.
      def int deadline=ticks()+2000000000
      while (load32(hdr, 24) & 1) == 0 && ticks()<deadline { msleep(1) }
      def bool done=(load32(hdr,24)&1)!=0
      if !done { _=waveOutReset(h) }
      if waveOutUnprepareHeader(h,hdr,hdr_size)!=MMSYSERR_NOERROR { return false }
      free(hdr)
      done
   } #else { return false } #endif
}
