import ActivityKit
import AlarmKit
import AVFoundation
import CryptoKit
import SwiftUI
import UserNotifications

/// Rings a kid's voice alarms. Apple's AlarmKit does it when Miru isn't in front. When Miru is in
/// front it shows its own full-screen alarm instead: AlarmKit alarms are reported not to show over an
/// app that's sideways, which is how the kids watch.
@Observable
@MainActor
final class HubAlarms {
    static let shared = HubAlarms()

    struct Ringing: Equatable, Identifiable {
        var id: String
        var text: String
        var picture: String
    }

    /// The alarm on screen now.
    private(set) var ringing: Ringing?
    /// What Apple's side allows, for the parent hub to show.
    private(set) var permission: AlarmManager.AuthorizationState = AlarmManager.shared.authorizationState
    private(set) var scheduledCount = 0
    private(set) var problem: String?

    private let store = HubStore.shared
    private var scheduling = false
    private var scheduleAgain = false
    private var rung: Set<String> = []
    private var window: UIWindow?
    private var repeating: Task<Void, Never>?
    private static let savedKey = "hub.alarms"
    private static let days = 7

    struct Metadata: AlarmMetadata {}

    private struct Planned {
        var id: UUID
        var date: Date
        var alarm: HubPlan.Alarm
    }

    // MARK: Permission

    func askPermission() async {
        permission = (try? await AlarmManager.shared.requestAuthorization()) ?? .denied
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        await schedule()
    }

    // MARK: Setting them

    /// Sets the next week of alarms on a kid's own iPad, and takes back any that no longer apply.
    /// They're set one day at a time instead of repeating, so a sick day can drop just that day.
    func schedule() async {
        guard !scheduling else {
            scheduleAgain = true
            return
        }
        scheduling = true
        repeat {
            scheduleAgain = false
            await scheduleOnce()
        } while scheduleAgain
        scheduling = false
    }

    private func scheduleOnce() async {
        permission = AlarmManager.shared.authorizationState
        let wanted = upcoming()
        let before = Set((UserDefaults.standard.stringArray(forKey: Self.savedKey) ?? []).compactMap(UUID.init))
        let keep = Set(wanted.map(\.id))
        let live = Set(((try? AlarmManager.shared.alarms) ?? []).map(\.id))
        let center = UNUserNotificationCenter.current()
        for old in before.subtracting(keep) {
            try? AlarmManager.shared.cancel(id: old)
            center.removePendingNotificationRequests(withIdentifiers: [old.uuidString])
        }
        problem = nil
        var set: Set<UUID> = []
        for item in wanted {
            if live.contains(item.id) {
                set.insert(item.id)
                continue
            }
            let sound = await HubVoice.shared.file(for: item.alarm.text)
            if permission == .authorized {
                do {
                    try await setAlarm(item, sound: sound)
                    set.insert(item.id)
                } catch {
                    problem = error.localizedDescription
                }
            } else {
                // Alarms weren't allowed: a notification with the same voice is the next best thing.
                await setNotification(item, sound: sound)
                set.insert(item.id)
            }
        }
        scheduledCount = set.count
        // Whatever failed is kept too, so a later pass still knows to take it back.
        UserDefaults.standard.set(set.union(before.intersection(keep)).map(\.uuidString), forKey: Self.savedKey)
    }

    private func upcoming() -> [Planned] {
        guard HubCloud.shared.joined, let kid = HubCloud.shared.kid else { return [] }
        let now = Date(), calendar = Calendar.current
        var found: [Planned] = []
        for offset in 0..<Self.days {
            let day = HubDay.adding(offset, to: store.today)
            guard let noon = HubDay.date(day) else { continue }
            for alarm in store.plan.alarms(for: kid, store.plan.moment(day)) {
                guard let date = calendar.date(bySettingHour: alarm.minutes / 60, minute: alarm.minutes % 60, second: 0, of: noon), date > now else { continue }
                found.append(Planned(id: Self.uuid("\(day)|\(alarm.minutes)|\(alarm.id)|\(alarm.text)"), date: date, alarm: alarm))
            }
        }
        // iOS caps how many an app may have waiting. The soonest ones matter.
        return Array(found.sorted { $0.date < $1.date }.prefix(60))
    }

    /// The same alarm always gets the same id, so setting it twice can't ring twice.
    static func uuid(_ text: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func setAlarm(_ item: Planned, sound: String?) async throws {
        let title = LocalizedStringResource(stringLiteral: "\(item.alarm.picture) \(item.alarm.text)")
        let alert: AlarmPresentation.Alert
        if #available(iOS 26.1, *) {
            alert = AlarmPresentation.Alert(title: title)
        } else {
            alert = AlarmPresentation.Alert(title: title, stopButton: AlarmButton(text: "OK", textColor: .white, systemImageName: "checkmark"))
        }
        let attributes = AlarmAttributes<Metadata>(presentation: AlarmPresentation(alert: alert), metadata: Metadata(), tintColor: .sunshine)
        _ = try await AlarmManager.shared.schedule(
            id: item.id,
            configuration: .alarm(schedule: .fixed(item.date), attributes: attributes, sound: sound.map { .named($0) } ?? .default))
    }

    private func setNotification(_ item: Planned, sound: String?) async {
        let content = UNMutableNotificationContent()
        content.title = "\(item.alarm.picture) \(item.alarm.text)"
        content.sound = sound.map { UNNotificationSound(named: UNNotificationSoundName($0)) } ?? .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: item.date)
        let request = UNNotificationRequest(identifier: item.id.uuidString, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// Rings for real in a few seconds, through Apple's alarm, so it can be tried with the iPad locked,
    /// in another app or sideways. Returns what went wrong, if anything.
    func test(in seconds: Double) async -> String? {
        if permission != .authorized { await askPermission() }
        let text = HubDefaults.testAlarm
        let item = Planned(id: UUID(), date: Date().addingTimeInterval(seconds), alarm: .init(id: "test", minutes: 0, text: text, picture: "🎒"))
        let sound = await HubVoice.shared.file(for: text)
        guard permission == .authorized else { return "Alarms aren't allowed for Miru. Turn them on in Settings, Apps, Miru." }
        do {
            try await setAlarm(item, sound: sound)
            testing = item
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var testing: Planned?

    // MARK: Ringing while Miru is in front

    /// Called about once a second while the app is open.
    func tick() {
        guard UIApplication.shared.applicationState == .active else { return }
        if let test = testing, test.date.timeIntervalSinceNow <= 1 {
            testing = nil
            takeOver(test.id)
            if test.date.timeIntervalSinceNow > -30 { ring(.init(id: test.id.uuidString, text: test.alarm.text, picture: test.alarm.picture)) }
            return
        }
        if store.practiceOffset != nil { return tickPractice() }
        guard HubCloud.shared.joined, let kid = HubCloud.shared.kid else { return }
        // Two seconds early, to take Apple's alarm back before it sounds, then ring here.
        let soon = Date().addingTimeInterval(2)
        let moment = HubMoment.at(soon)
        for alarm in store.plan.alarms(for: kid, moment) where alarm.minutes == moment.minutes {
            let name = "\(moment.day)|\(alarm.minutes)|\(alarm.id)|\(alarm.text)"
            guard rung.insert(name).inserted else { continue }
            // Opened partway through that minute: Apple's alarm already rang.
            guard Calendar.current.component(.second, from: soon) < 10 else { continue }
            takeOver(Self.uuid(name))
            ring(.init(id: name, text: alarm.text, picture: alarm.picture))
        }
    }

    /// A pretend morning rings on screen only, for whichever kid is open.
    private func tickPractice() {
        guard let kid = practiceKid else { return }
        let moment = store.moment
        for alarm in store.plan.alarms(for: kid, moment) where alarm.minutes == moment.minutes {
            guard rung.insert("practice|\(store.practiceOffset ?? 0)|\(alarm.minutes)|\(alarm.id)").inserted else { continue }
            ring(.init(id: alarm.id, text: alarm.text, picture: alarm.picture))
        }
    }

    /// Set by the kid's screen that's open.
    var practiceKid: String?

    private func takeOver(_ id: UUID) {
        try? AlarmManager.shared.cancel(id: id)
        try? AlarmManager.shared.stop(id: id)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id.uuidString])
    }

    private func ring(_ alarm: Ringing) {
        // Two at once (a task and its list): say both, one after the other, on one screen.
        if let current = ringing {
            ringing = Ringing(id: current.id + alarm.id, text: current.text + " " + alarm.text, picture: current.picture)
        } else {
            ringing = alarm
        }
        showWindow()
        repeating?.cancel()
        repeating = Task {
            // Up to two minutes, then it gives up quietly.
            for _ in 0..<15 {
                guard let text = ringing?.text, !Task.isCancelled else { return }
                Speaker.shared.say(text)
                try? await Task.sleep(for: .seconds(8))
            }
            stop()
        }
    }

    func stop() {
        repeating?.cancel()
        repeating = nil
        ringing = nil
        Speaker.shared.stop()
        window?.isHidden = true
        window = nil
    }

    /// Its own window, so it covers a playing video and any open sheet.
    private func showWindow() {
        guard window == nil, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }) else { return }
        let made = UIWindow(windowScene: scene)
        made.windowLevel = .alert + 1
        made.rootViewController = UIHostingController(rootView: HubAlarmScreen())
        made.isHidden = false
        window = made
    }
}

/// The whole screen while an alarm rings.
private struct HubAlarmScreen: View {
    @State private var wiggle = false

    var body: some View {
        ZStack {
            LinearGradient(colors: [.sunshine, .coral], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            VStack(spacing: 24) {
                Spacer()
                Text(HubAlarms.shared.ringing?.picture ?? "⏰")
                    .font(.system(size: 130))
                    .rotationEffect(.degrees(wiggle ? 9 : -9))
                    .animation(.easeInOut(duration: 0.28).repeatForever(autoreverses: true), value: wiggle)
                    .accessibilityHidden(true)
                Text(HubAlarms.shared.ringing?.text ?? "")
                    .font(.kid(38))
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, 30)
                Spacer()
                Button { HubAlarms.shared.stop() } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 44, weight: .heavy))
                        .foregroundStyle(.white)
                        .frame(maxWidth: 320, minHeight: 86)
                        .background(Capsule().fill(Color.ink))
                }
                .buttonStyle(BouncyButtonStyle())
                .accessibilityLabel("OK")
                .padding(.bottom, 30)
            }
        }
        .onAppear { wiggle = true }
    }
}

/// Turns words into a sound file in the iPad's own voice, so an alarm can talk while Miru is closed.
@MainActor
final class HubVoice {
    static let shared = HubVoice()
    private var making: [String: Task<String?, Never>] = [:]

    private static var folder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("Sounds")
    }

    /// The name of a sound file saying these words, made once and kept.
    func file(for text: String) async -> String? {
        // The recorded Sparkles voice when there's a clip of these words, else this iPad's best voice.
        let recorded = SpokenLine.recording(saying: text)
        let voice = recorded == nil ? Speaker.shared.currentVoice?.id ?? "" : "sparkles"
        let hash = SHA256.hash(data: Data("\(voice)|\(text)".utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
        let name = "hub-\(hash).caf"
        if FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent(name).path) { return name }
        if let running = making[name] { return await running.value }
        let task = Task {
            if let recorded { return Self.copy(recorded, name: name) }
            return await self.make(text, voice: voice, name: name)
        }
        making[name] = task
        defer { making[name] = nil }
        return await task.value
    }

    /// Alarms can't play an MP3, so the clip is rewritten as plain sound with a little quiet around it.
    private static func copy(_ clip: URL, name: String) -> String? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = folder.appendingPathComponent("draft-\(name)")
        do {
            let from = try AVAudioFile(forReading: clip)
            let format = from.processingFormat
            guard let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(from.length)) else { return nil }
            try from.read(into: sound)
            func quiet(_ seconds: Double) -> AVAudioPCMBuffer? {
                let frames = AVAudioFrameCount(format.sampleRate * seconds)
                let gap = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)
                gap?.frameLength = frames
                return gap
            }
            try autoreleasepool {
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                                               AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                                               AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
                let to = try AVAudioFile(forWriting: draft, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved)
                if let gap = quiet(0.3) { try to.write(from: gap) }
                try to.write(from: sound)
                if let gap = quiet(1.2) { try to.write(from: gap) }
            }
            try FileManager.default.moveItem(at: draft, to: folder.appendingPathComponent(name))
            return name
        } catch {
            try? FileManager.default.removeItem(at: draft)
            return nil
        }
    }

    private func make(_ text: String, voice: String, name: String) async -> String? {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        // Written under another name first, so a half-made file is never used.
        let draft = Self.folder.appendingPathComponent("draft-\(name)")
        let utterance = AVSpeechUtterance(string: text)
        if !voice.isEmpty { utterance.voice = AVSpeechSynthesisVoice(identifier: voice) }
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        let writer = AVSpeechSynthesizer()
        let recorder = Recorder(url: draft)
        let ok: Bool = await withCheckedContinuation { done in
            recorder.finished = { done.resume(returning: $0) }
            writer.write(utterance) { recorder.take($0) }
            // A voice that never finishes shouldn't hold up the other alarms.
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { recorder.finish(false) }
        }
        withExtendedLifetime(writer) {}
        guard ok, (try? FileManager.default.moveItem(at: draft, to: Self.folder.appendingPathComponent(name))) != nil else {
            try? FileManager.default.removeItem(at: draft)
            return nil
        }
        return name
    }

    private final class Recorder: @unchecked Sendable {
        private let url: URL
        private var file: AVAudioFile?
        private let lock = NSLock()
        var finished: ((Bool) -> Void)?

        init(url: URL) { self.url = url }

        func take(_ buffer: AVAudioBuffer) {
            guard let sound = buffer as? AVAudioPCMBuffer else { return }
            // An empty buffer means it's done talking.
            guard sound.frameLength > 0 else { return finish(file != nil) }
            do {
                if file == nil {
                    file = try AVAudioFile(forWriting: url, settings: sound.format.settings, commonFormat: sound.format.commonFormat, interleaved: sound.format.isInterleaved)
                    try silence(sound.format, seconds: 0.3)
                }
                try file?.write(from: sound)
            } catch {
                finish(false)
            }
        }

        private func silence(_ format: AVAudioFormat, seconds: Double) throws {
            let frames = AVAudioFrameCount(format.sampleRate * seconds)
            guard let gap = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
            gap.frameLength = frames
            try file?.write(from: gap)
        }

        func finish(_ ok: Bool) {
            lock.lock()
            let tell = finished
            finished = nil
            lock.unlock()
            guard let tell else { return }
            // A little quiet at the end, since the alarm loops.
            if ok, let format = file?.processingFormat { try? silence(format, seconds: 1.2) }
            file = nil
            tell(ok)
        }
    }
}
