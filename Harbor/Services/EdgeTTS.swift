import Foundation
import AVFoundation
import SwiftEdgeTTS

/// Harbor 对 Edge TTS 的门面：底层使用 [SwiftEdgeTTS](https://github.com/herrkaefer/SwiftEdgeTTS)（GEC v2 / 当前协议）。
/// 对外 API（popularVoices / synthesize / preferredVoice / EdgeTTSPlayer）保持兼容。
enum EdgeTTS {
    static let defaultChineseVoice = "zh-CN-YunyangNeural"
    static let defaultEnglishVoice = "en-US-EmmaMultilingualNeural"
    static let defaultTurkishVoice = "tr-TR-EmelNeural"

    static let popularVoices: [(id: String, name: String)] = [
        ("zh-CN-YunyangNeural", "云扬（男·普通话）"),
        ("zh-CN-XiaoxiaoNeural", "晓晓（女·普通话）"),
        ("zh-CN-YunxiNeural", "云希（男·普通话）"),
        ("zh-CN-XiaoyiNeural", "晓伊（女·普通话）"),
        ("zh-CN-liaoning-XiaobeiNeural", "晓北（女·东北）"),
        ("zh-TW-HsiaoChenNeural", "曉臻（女·台湾）"),
        ("zh-HK-HiuMaanNeural", "曉曼（女·粤语）"),
        ("en-US-EmmaMultilingualNeural", "Emma（女·美式）"),
        ("en-US-AndrewMultilingualNeural", "Andrew（男·美式）"),
        ("en-GB-SoniaNeural", "Sonia（女·英式）"),
        ("ja-JP-NanamiNeural", "七海（女·日语）"),
        ("ko-KR-SunHiNeural", "SunHi（女·韩语）"),
        ("tr-TR-EmelNeural", "Emel（女·土耳其语）"),
        ("tr-TR-AhmetNeural", "Ahmet（男·土耳其语）"),
    ]

    enum TTSError: LocalizedError {
        case emptyText
        case badURL
        case noAudio
        case network(String)
        case cancelled

        var errorDescription: String? {
            switch self {
            case .emptyText: return "没有可朗读的文本"
            case .badURL: return "TTS 地址无效"
            case .noAudio: return "未收到音频数据，请稍后重试"
            case .network(let s): return s
            case .cancelled: return "已取消"
            }
        }
    }

    /// 将文本合成为 MP3 数据（库内自动分块）
    static func synthesize(
        text: String,
        voice: String,
        rate: String = "+0%",
        pitch: String = "+0Hz",
        volume: String = "+0%",
        isCancelled: (() -> Bool)? = nil
    ) async throws -> Data {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw TTSError.emptyText }
        if isCancelled?() == true { throw TTSError.cancelled }

        let service = EdgeTTSService()
        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("harbor-edge-\(UUID().uuidString).mp3")
        defer { try? FileManager.default.removeItem(at: out) }

        do {
            try await service.synthesize(
                text: cleaned,
                voice: voice,
                outputURL: out,
                rate: rate,
                volume: volume,
                pitch: pitch
            )
        } catch is CancellationError {
            throw TTSError.cancelled
        } catch {
            if isCancelled?() == true { throw TTSError.cancelled }
            let msg = error.localizedDescription
            if msg.isEmpty {
                throw TTSError.network("Edge TTS 合成失败")
            }
            throw TTSError.network(msg)
        }

        if isCancelled?() == true { throw TTSError.cancelled }
        let data = try Data(contentsOf: out)
        guard !data.isEmpty else { throw TTSError.noAudio }
        return data
    }

    static func preferredVoice(for text: String, configured: String?) -> String {
        if let configured, !configured.isEmpty { return configured }
        switch BookLanguageDetect.tag(for: text) {
        case "zh": return defaultChineseVoice
        case "ja": return "ja-JP-NanamiNeural"
        case "ko": return "ko-KR-SunHiNeural"
        case "tr": return defaultTurkishVoice
        default:
            if isMostlyTurkish(text) { return defaultTurkishVoice }
            return defaultEnglishVoice
        }
    }

    private static func isMostlyTurkish(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let special: Set<Character> = Set("ğüşıöçĞÜŞİÖÇ")
        var letters = 0
        var latin = 0
        var trMark = 0
        for ch in trimmed {
            if ch.isNewline || ch.isWhitespace || ch.isPunctuation || ch.isSymbol || ch.isNumber { continue }
            letters += 1
            if special.contains(ch) {
                trMark += 1
                latin += 1
            } else if ch.isLetter {
                if let v = ch.unicodeScalars.first?.value {
                    if (0x3040...0x30FF).contains(v) || (0x4E00...0x9FFF).contains(v)
                        || (0xAC00...0xD7AF).contains(v) {
                        continue
                    }
                }
                latin += 1
            }
        }
        if letters <= 40, trMark >= 2 { return true }
        return trMark >= 2 && Double(trMark) / Double(max(1, latin)) >= 0.04
    }

    /// 倍速 0.5～2.0 → SSML rate（如 +20% / -15%）
    static func rateString(from multiplier: Double) -> String {
        let clamped = min(2.0, max(0.5, multiplier))
        let pct = Int(((clamped - 1.0) * 100.0).rounded())
        if pct >= 0 { return "+\(pct)%" }
        return "\(pct)%"
    }
}

@MainActor
final class EdgeTTSPlayer: ObservableObject {
    static let shared = EdgeTTSPlayer()

    @Published var isPlaying = false
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var playbackProgress: Double = 0

    private var player: AVAudioPlayer?
    private var session = 0

    func stop() {
        session += 1
        player?.stop()
        player = nil
        isPlaying = false
        isLoading = false
        playbackProgress = 0
    }

    func toggle(text: String, voice: String?, rate: Double = 1.0) async {
        if isPlaying || isLoading {
            stop()
            return
        }
        await play(text: text, voice: voice, rate: rate)
    }

    func play(text: String, voice: String?, rate: Double = 1.0) async {
        stop()
        let mySession = session
        isLoading = true
        errorMessage = nil
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let resolved = EdgeTTS.preferredVoice(for: text, configured: voice)
            let rateStr = EdgeTTS.rateString(from: rate)
            let data = try await EdgeTTS.synthesize(text: text, voice: resolved, rate: rateStr) {
                mySession != self.session
            }
            guard mySession == session else { return }
            let p = try AVAudioPlayer(data: data)
            p.prepareToPlay()
            player = p
            isLoading = false
            isPlaying = true
            playbackProgress = 0
            p.play()
            while p.isPlaying {
                if mySession != session { return }
                let dur = p.duration
                if dur > 0.05 {
                    playbackProgress = min(1, max(0, p.currentTime / dur))
                }
                try await Task.sleep(nanoseconds: 120_000_000)
            }
            if mySession == session {
                playbackProgress = 1
                isPlaying = false
                player = nil
            }
        } catch {
            if mySession == session {
                isLoading = false
                isPlaying = false
                if let e = error as? EdgeTTS.TTSError, case .cancelled = e {
                    errorMessage = nil
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
