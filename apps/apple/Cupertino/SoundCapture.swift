import AVFoundation
import Foundation

/// Recording from the microphone, behind `allowRecording` and nothing else.
///
/// Split from `SoundDevices` on the permission line: everything there needs no
/// grant at all, everything here needs `kTCCServiceMicrophone`. Keeping them in
/// one file would make it easy to reach the second while meaning the first.
///
/// ## This is the first stateful thing in the project
///
/// Every other tool is request/response. A recording outlives the call that
/// started it, which is only possible because a swift-hosted surface is served
/// in-process by a host that does not respawn between requests. Four
/// consequences, and all four are load-bearing:
///
/// - `status()` reads the live recorder rather than a cached struct, so a
///   recording that died on its own is reported as stopped rather than as
///   still running.
/// - `start` REFUSES when one is already running. Opening a second recorder
///   would leave the first orphaned and its file unfinalised — the audio
///   analogue of the stranded screenshot instance that strands a bundle id.
/// - `finishForTermination()` must run when the app quits. See below; this is
///   the difference between a file and nothing.
/// - An idle-sleep assertion is held for as long as the recording is, because a
///   call nobody is waiting on is a call the Mac is free to sleep through. See
///   `takeSleepAssertion`.
///
/// ## CAF, never m4a, and it is not a style preference
///
/// Measured in `docs/sound.md`: the same AAC codec in the two containers
/// produces byte-identical output, and then
///
///     afinfo trunc-out.m4a  ->  Fail: AudioFileOpenURL failed
///     afinfo trunc-out.caf  ->  estimated duration: 3.503991 sec
///
/// An MPEG-4 writes its `moov` atom on close, so a recording interrupted by the
/// app dying cannot be opened AT ALL — not a short file, no file. A CAF opens
/// with its header intact and only fails at the missing tail. For a tool whose
/// whole point is "record the meeting", that is the difference between losing an
/// hour and losing the last few seconds, and it costs nothing.
///
/// ## Nothing here is invisible
///
/// macOS shows a non-suppressible orange indicator naming Cupertino for as long
/// as the microphone is live, and the copy must never imply otherwise. Routing
/// this through QuickTime would have made that indicator say *QuickTime* —
/// borrowed visibility that hides the agent behind an app the user never asked
/// to record. See `docs/sound.md`.
@MainActor
final class SoundCapture: NSObject {
  static let shared = SoundCapture()

  enum Failure: Error, CustomStringConvertible {
    case alreadyRecording(path: String)
    case notRecording
    case permissionDenied
    case noInputDevice
    case destinationRefused(String)
    case recorderRefused(String)

    var description: String {
      switch self {
      case .alreadyRecording(let path):
        return
          "A recording is already running, writing to \(path). Stop it before starting another."
      case .notRecording:
        return "Nothing is recording."
      case .permissionDenied:
        return
          "Microphone access is denied. Grant it in System Settings › Privacy & Security › "
          + "Microphone, for Cupertino."
      case .noInputDevice:
        return "No audio input device on this Mac."
      case .destinationRefused(let path):
        return "Refusing to write to \(path): recordings stay inside \(SoundCapture.root.path)."
      case .recorderRefused(let why):
        return "The recorder refused to start: \(why)"
      }
    }
  }

  nonisolated struct Status {
    let recording: Bool
    let path: String?
    let seconds: Double
    let peakDBFS: Float
    let deviceUID: String?

    /// A capture whose peak never rose above this is reported as silent. The
    /// probe measured −19.1 dBFS speaking normally and −32.2 dBFS in a quiet
    /// room, so this sits below both: it separates "a dead or muted device"
    /// from "a quiet room", not speech from silence.
    static let silenceFloor: Float = -55

    var silent: Bool { peakDBFS <= Status.silenceFloor }
  }

  /// The default input a recording changed, to be put back when it ends.
  ///
  /// `AVAudioRecorder` records from the system default and offers no device of
  /// its own, so recording from a chosen microphone means making it the
  /// default, for every app. What was there before is the person's setting: it
  /// comes back when the recording ends, unless they have changed it since.
  nonisolated struct InputLoan {
    var current: () -> String? = { SoundDevices.all().first(where: \.isDefaultInput)?.uid }
    var set: (String) throws -> Void = {
      try SoundDevices.setDefaultDevice(uid: $0, forInput: true)
    }
    private var taken: (chosen: String, before: String)?

    init() {}
    init(current: @escaping () -> String?, set: @escaping (String) throws -> Void) {
      self.current = current
      self.set = set
    }

    mutating func take(_ uid: String) {
      giveBack()
      let before = current()
      guard before != uid, (try? set(uid)) != nil else { return }
      // With no default before there is nothing to go back to. Not read back
      // here: CoreAudio can take a moment to report the change.
      if let before { taken = (uid, before) }
    }

    mutating func giveBack() {
      guard let (chosen, before) = taken else { return }
      taken = nil
      // `before` as well: a recording refused at once ends before CoreAudio has
      // reported the switch, which would then land with nobody to undo it.
      let now = current()
      guard now == chosen || now == before else { return }
      try? set(before)
    }
  }
  private var input = InputLoan()

  private var recorder: AVAudioRecorder?
  private var target: URL?
  private var deviceUID: String?
  /// The connection that started this recording, so `connectionClosed` can end
  /// it. nil for a caller that has no connection — `sound-check`.
  private var owner: UUID?
  /// Peak is sampled while running because `AVAudioRecorder` only reports the
  /// level at the instant it is asked. A single reading at `stop` would say
  /// whatever the last moment happened to be.
  private var peak: Float = -160
  private var meterTimer: Timer?
  /// Held for exactly as long as a recording is live. See `takeSleepAssertion`.
  private var sleepAssertion: (any NSObjectProtocol)?

  // ─── destination ──────────────────────────────────────────────────────────

  /// Where recordings may be written. The same confinement `ScreenCapture` and
  /// the three `save_attachment` tools use: a root, and a caller may only
  /// SELECT inside it.
  nonisolated static var root: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
  }

  private static func destination(in directory: URL?) throws -> URL {
    let base = root.resolvingSymlinksInPath()
    var dir = base
    if let directory {
      let asked = directory.resolvingSymlinksInPath()
      // Lexical containment after resolving, with a trailing separator on the
      // prefix so `/Downloads-evil` cannot pass as being inside `/Downloads`.
      guard asked.path == base.path || asked.path.hasPrefix(base.path + "/") else {
        throw Failure.destinationRefused(directory.path)
      }
      dir = asked
    }
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

    let stamp = ISO8601DateFormatter()
    stamp.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
    let leaf =
      "cupertino-sound-"
      + stamp.string(from: Date()).replacingOccurrences(of: ":", with: "") + ".caf"
    return dir.appendingPathComponent(leaf)
  }

  // ─── lifecycle ────────────────────────────────────────────────────────────

  func start(deviceUID uid: String?, directory: URL?, owner: UUID? = nil) throws -> String {
    if let recorder, recorder.isRecording {
      throw Failure.alreadyRecording(path: target?.path ?? "an unknown path")
    }

    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      throw Failure.permissionDenied
    }

    // Refused before the default input is touched.
    let url = try SoundCapture.destination(in: directory)

    // Selecting a device means making it the default input for the duration:
    // see `InputLoan`. Stated plainly in the diagnostics because it is a side
    // effect a caller would not expect from "record from this microphone".
    if let uid {
      guard let device = SoundDevices.device(uid: uid), device.canRecord else {
        throw Failure.noInputDevice
      }
      input.take(uid)
    }
    var started = false
    defer { if !started { input.giveBack() } }

    // AAC in a CAF container. `AVAudioRecorder` picks the container from the
    // file extension, so the `.caf` leaf above is not cosmetic.
    let settings: [String: Any] = [
      AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
      AVSampleRateKey: 44100.0,
      AVNumberOfChannelsKey: 1,
      AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
    ]

    // 0600, as a screen capture is: a recording is whatever was said in the
    // room. The recorder creates the file itself and with the default mode, so
    // the umask covers its creation — process-wide and briefly, the trade
    // `ServerHost.openSocket` makes around `bind` — and the chmod after `record`
    // and again after `stop` covers a writer that creates it later than that.
    let inheritedMask = umask(0o077)
    defer { umask(inheritedMask) }
    let made: AVAudioRecorder
    do {
      made = try AVAudioRecorder(url: url, settings: settings)
    } catch {
      throw Failure.recorderRefused(error.localizedDescription)
    }
    made.isMeteringEnabled = true
    guard made.record() else {
      throw Failure.recorderRefused(
        "AVAudioRecorder.record() returned false. The grant may belong to a different copy of "
          + "this bundle.")
    }
    Self.makePrivate(url)

    started = true
    recorder = made
    target = url
    deviceUID = uid
    self.owner = owner
    peak = -160
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.sampleMeter() }
    }
    RunLoop.main.add(timer, forMode: .common)
    meterTimer = timer
    takeSleepAssertion()

    return url.path
  }

  private func sampleMeter() {
    guard let recorder else { return }
    // A recording that stopped on its own — device unplugged, session
    // interrupted — is the one path where nothing will call `stop()`. The
    // assertion has to come off here or it outlives what it was taken for,
    // and the timer sampling a dead recorder has nothing left to read.
    guard recorder.isRecording else {
      releaseSleepAssertion()
      input.giveBack()
      meterTimer?.invalidate()
      meterTimer = nil
      return
    }
    recorder.updateMeters()
    peak = max(peak, recorder.peakPower(forChannel: 0))
  }

  struct Finished {
    let path: String
    let bytes: Int
    let seconds: Double
    let silent: Bool
    let peakDBFS: Float
  }

  @discardableResult
  func stop() throws -> Finished {
    guard let recorder, let url = target else { throw Failure.notRecording }
    sampleMeter()
    let seconds = recorder.currentTime
    // `stop()` is what finalises the container. Everything after this line is
    // reporting; everything before it is a file that does not exist yet.
    recorder.stop()
    input.giveBack()
    Self.makePrivate(url)
    releaseSleepAssertion()
    meterTimer?.invalidate()
    meterTimer = nil
    self.recorder = nil
    self.target = nil
    self.deviceUID = nil
    self.owner = nil

    let bytes =
      (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    return Finished(
      path: url.path,
      bytes: bytes,
      seconds: seconds,
      silent: peak <= Status.silenceFloor,
      peakDBFS: peak)
  }

  func status() -> Status {
    // Read the recorder, never a cached flag: a recording that stopped on its
    // own — the device unplugged, the session interrupted — must report as
    // stopped rather than as still running.
    guard let recorder, recorder.isRecording else {
      return Status(recording: false, path: nil, seconds: 0, peakDBFS: peak, deviceUID: nil)
    }
    sampleMeter()
    return Status(
      recording: true,
      path: target?.path,
      seconds: recorder.currentTime,
      peakDBFS: peak,
      deviceUID: deviceUID)
  }

  // ─── ending without a stop call ───────────────────────────────────────────

  /// The connection that started a recording has gone.
  ///
  /// Until this, a recording outlived everything that could end it except the
  /// app quitting: the client that asked for it could disconnect, the editor
  /// could close, and the microphone stayed live with the orange indicator up
  /// and nobody left holding a `stop_recording` to call. Finalised rather than
  /// discarded — the file is what somebody asked for, and the log line says
  /// where it is.
  nonisolated static func connectionClosed(_ connection: UUID) {
    Task { @MainActor in
      guard shared.owner == connection else { return }
      shared.end(because: "its client disconnected")
    }
  }

  /// The settings no longer allow a recording: Sound was switched off, or
  /// `allowRecording` was.
  ///
  /// The gate going off is the case that needed this most. It unregisters
  /// `apple_sound_stop_recording` along with the rest, so a recording running
  /// when somebody switched recording OFF could no longer be stopped by the
  /// agent either — the switch read as "no more recording" and did the opposite
  /// of stopping one.
  nonisolated static func revoke(_ reason: String) {
    Task { @MainActor in shared.end(because: reason) }
  }

  private func end(because reason: String) {
    guard recorder != nil, let done = try? stop() else { return }
    hostLog(
      "sound", .info,
      "recording stopped — \(reason). Kept at \(done.path) "
        + "(\(String(format: "%.1f", done.seconds)) s, \(done.bytes) bytes"
        + (done.silent ? ", silent" : "") + ")")
  }

  /// 0600, as `ScreenCapture.writePNG` sets on a capture. Best effort: a file
  /// the recorder has not created yet is caught by the call after `stop`.
  private nonisolated static func makePrivate(_ url: URL) {
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  /// Called from the app's termination handler. Without this a quit during a
  /// recording leaves an unfinalised file — and for the m4a container this
  /// project deliberately does NOT use, that would be a total loss rather than
  /// a truncated one. CAF survives it; finalising properly is still correct.
  func finishForTermination() {
    releaseSleepAssertion()
    // After the recorder stops, on the way out: this runs whichever return is taken.
    defer { input.giveBack() }
    guard let recorder, recorder.isRecording else { return }
    recorder.stop()
    if let target { Self.makePrivate(target) }
    meterTimer?.invalidate()
    meterTimer = nil
  }

  // ─── idle sleep ───────────────────────────────────────────────────────────

  /// Idle sleep, held off for the length of a recording and not one second
  /// longer.
  ///
  /// This is one of two places in the project that touch the Mac's power
  /// behaviour, and the narrowness is the point. The other is a driving
  /// session's display assertion (`DrivingSession`). Every other tool is
  /// request/response and finishes in the time a caller is waiting on it;
  /// a recording is the one thing that runs for an hour with nobody at the
  /// keyboard, which is precisely the condition idle sleep waits for. Sleeping
  /// mid-recording is the same interruption class the CAF container was chosen
  /// to survive — this stops it happening in the first place, and the container
  /// still covers the cases it cannot (a crash, a forced quit, no power).
  ///
  /// `.idleSystemSleepDisabled` registers as `PreventUserIdleSystemSleep`,
  /// measured with `pmset -g assertions`: the assertion `caffeinate -i` takes,
  /// which holds on battery. `PreventSystemSleep` — `caffeinate -s`, ignored on
  /// battery — is deliberately not taken: a closed lid should still sleep, and
  /// a recording is not a reason to override an explicit instruction to sleep.
  ///
  /// `coreaudiod` takes an assertion of its own for the audio-out device, so it
  /// may well cover audio-in too. Nothing documents that it does, the resource
  /// it names is the device rather than this recording, and the cost of being
  /// wrong is an hour of meeting with its tail missing.
  ///
  /// The reason string is user-visible: it is what `pmset -g assertions` prints
  /// beside Cupertino when somebody asks their Mac why it will not sleep.
  private func takeSleepAssertion() {
    guard sleepAssertion == nil else { return }
    sleepAssertion = ProcessInfo.processInfo.beginActivity(
      options: .idleSystemSleepDisabled,
      reason: "Cupertino is recording audio")
  }

  private func releaseSleepAssertion() {
    guard let sleepAssertion else { return }
    ProcessInfo.processInfo.endActivity(sleepAssertion)
    self.sleepAssertion = nil
  }
}
