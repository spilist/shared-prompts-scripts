import Foundation
import AVFoundation

// Tiny native mic recorder for ear_dictate.lua.
//
// Records the macOS default input device to a 16 kHz mono 16-bit WAV until it
// receives SIGINT/SIGTERM (or an optional max-seconds backstop elapses), then stops
// cleanly — AVAudioRecorder.stop() finalizes the WAV — and exits 0.
//
// Why not ffmpeg: ffmpeg's avfoundation input ignores SIGINT/SIGTERM and buffers all
// audio until finalize, so on-demand stop either loses every byte (SIGKILL) or runs to
// the -t cap. AVAudioRecorder uses the same AVFoundation/CoreAudio stack the browser's
// MediaRecorder uses and stops on demand reliably.
//
// Usage: ear_recorder <output.wav> [maxSeconds]
// Build: swiftc -O ear_recorder.swift -o ear_recorder

let args = CommandLine.arguments
guard args.count >= 2 else {
  FileHandle.standardError.write("usage: ear_recorder <output.wav> [maxSeconds]\n".data(using: .utf8)!)
  exit(2)
}
let outURL = URL(fileURLWithPath: args[1])
let maxSeconds: Double? = args.count >= 3 ? Double(args[2]) : nil

let settings: [String: Any] = [
  AVFormatIDKey: Int(kAudioFormatLinearPCM),
  AVSampleRateKey: 16000.0,
  AVNumberOfChannelsKey: 1,
  AVLinearPCMBitDepthKey: 16,
  AVLinearPCMIsFloatKey: false,
  AVLinearPCMIsBigEndianKey: false,
]

var recorder: AVAudioRecorder?

func stopAndExit() {
  recorder?.stop()  // finalizes the WAV
  usleep(120_000)   // small beat so the file is closed on disk before we exit
  exit(0)
}

do {
  let r = try AVAudioRecorder(url: outURL, settings: settings)
  guard r.record() else {
    FileHandle.standardError.write("record() returned false (microphone permission?)\n".data(using: .utf8)!)
    exit(1)
  }
  recorder = r
} catch {
  FileHandle.standardError.write("record error: \(error)\n".data(using: .utf8)!)
  exit(1)
}

// Stop cleanly on SIGINT/SIGTERM (dispatch sources; default disposition ignored).
signal(SIGINT, SIG_IGN)
signal(SIGTERM, SIG_IGN)
var sources: [DispatchSourceSignal] = []
for sig in [SIGINT, SIGTERM] {
  let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
  src.setEventHandler { stopAndExit() }
  src.resume()
  sources.append(src)
}

// Optional hard backstop in case the controller never sends a signal.
if let m = maxSeconds, m > 0 {
  DispatchQueue.main.asyncAfter(deadline: .now() + m) { stopAndExit() }
}

RunLoop.main.run()
