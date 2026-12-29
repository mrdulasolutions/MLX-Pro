import AppKit
import AVFoundation
import UniformTypeIdentifiers

enum FileKind: String, Codable, CaseIterable {
    case document, image, video, audio
    var symbol: String {
        switch self {
        case .document: "doc.text"
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        }
    }
    var title: String {
        switch self {
        case .document: "Documents & code"
        case .image: "Images"
        case .video: "Video frames"
        case .audio: "Audio"
        }
    }
    var types: [UTType] {
        switch self {
        case .document: [.text, .pdf, .rtf, .sourceCode, .json, .xml] + ["docx","md","log","jsonl","yaml","toml","srt"].compactMap { UTType(filenameExtension: $0) }
        case .image: [.jpeg, .png, .heic, .tiff, .webP]
        case .video: [.mpeg4Movie, .quickTimeMovie] + ["m4v"].compactMap { UTType(filenameExtension: $0) }
        case .audio: [.mp3, .wav, .aiff, .mpeg4Audio, .audio]
        }
    }

    static func identify(_ url: URL) throws -> Self {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "jpeg","jpg","png","heic","tif","tiff","webp": return .image
        case "mov","mp4","m4v": return .video
        case "mp3","wav","aiff","aif","m4a","aac","flac","caf": return .audio
        case "pdf","docx","rtf","csv","tsv","srt","json","jsonl","md","txt","log","yaml","toml","yml","xml": return .document
        default:
            if UTType(filenameExtension: ext)?.conforms(to: .text) == true { return .document }
            throw ChatFailure("Unsupported file. Choose a PDF, DOCX, text, code or a compatible media file.")
        }
    }
}

struct ModelInputs {
    var vision = false
    var sound = false

    init(folder: URL, config: [String: Any], runtime: URL) {
        let fm = FileManager.default
        guard let family = config["model_type"] as? String,
              let data = try? Data(contentsOf: runtime.appendingPathComponent("media.json")),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data),
              let supported = map[family],
              ["processor_config.json","preprocessor_config.json"].contains(where: {
                  fm.fileExists(atPath: folder.appendingPathComponent($0).path)
              }) else { return }
        let index = folder.appendingPathComponent("model.safetensors.index.json")
        let names: [String]
        if fm.fileExists(atPath: index.path) {
            guard let bytes = try? Data(contentsOf: index),
                  let document = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  let weights = document["weight_map"] as? [String: String] else { return }
            names = Array(weights.keys)
        } else {
            // A text conversion can retain a multimodal config. Inspect only the
            // bounded safetensors header, never map the actual weights into Chat.
            let weights = folder.appendingPathComponent("model.safetensors")
            guard let file = try? FileHandle(forReadingFrom: weights) else { return }
            defer { try? file.close() }
            guard let prefix = try? file.read(upToCount: 8), prefix.count == 8 else { return }
            let length = prefix.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
            guard length > 0, length <= 16_777_216, let bytes = try? file.read(upToCount: Int(length)),
                  let header = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return }
            names = Array(header.keys)
        }
        vision = supported.contains("image") && config["vision_config"] is [String: Any]
            && names.contains(where: { $0.contains("vision") || $0.contains("visual") })
        sound = supported.contains("audio") && config["audio_config"] is [String: Any]
            && names.contains(where: { $0.contains("audio_tower") || $0.contains("audio_encoder") })
    }
}

struct ChatAttachment: Identifiable, Codable, Sendable {
    var id = UUID()
    let kind: FileKind
    let name: String
    var text = ""
    var data: [Data] = []
    var pdf: PDFReport?
    var readableText: String { pdf == nil ? text : PDFReport.display(text) }
    var detail: String {
        switch kind {
        case .document: pdf?.summary ?? "\(text.count.formatted()) characters"
        case .image: "Image"
        case .video: "\(data.count) frames, no sound"
        case .audio: "\((Double(data.first?.count ?? 0) / 32000).formatted(.number.precision(.fractionLength(1)))) seconds"
        }
    }

    static func prepare(_ url: URL, runtime: URL, python: URL, textByteLimit: Int = 24_000,
                        progress: PDFReader.Progress? = nil) async throws -> Self {
        guard url.isFileURL else { throw ChatFailure("Choose a file stored on this Mac.") }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        let kind = try FileKind.identify(url)
        let maximum = kind == .video ? 300 : 32
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maximum * 1_000_000 else {
            throw ChatFailure("Choose a nonempty \(kind.rawValue) file up to \(maximum) MB.")
        }
        var file = ChatAttachment(kind: kind, name: url.lastPathComponent)
        switch kind {
        case .document:
            let text: String?
            switch url.pathExtension.lowercased() {
            case "pdf":
                let parsed = try await PDFReader.read(url, limit: textByteLimit, progress: progress)
                text = parsed.0
                file.pdf = parsed.1
            case "docx":
                let p = Process(), output = Pipe()
                p.executableURL = python
                p.arguments = ["-IB", runtime.appendingPathComponent("document.py").path, url.path]
                p.standardOutput = output
                p.standardError = FileHandle.nullDevice
                try p.run()
                let bytes = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                text = p.terminationStatus == 0 ? String(data: bytes, encoding: .utf8) : nil
            case "rtf":
                text = NSAttributedString(rtf: try Data(contentsOf: url), documentAttributes: nil)?.string
            default: text = String(data: try Data(contentsOf: url), encoding: .utf8)
            }
            guard let text, !text.contains("\0"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ChatFailure("No readable text found. Try a clearer PDF, DOCX, RTF or UTF-8 file.")
            }
            guard text.utf8.count <= textByteLimit else {
                throw ChatFailure("This file has more than \(textByteLimit / 1000) KB of text. Use a shorter excerpt.")
            }
            file.text = text
        case .image:
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumb = CGImageSourceCreateThumbnailAtIndex(image, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) else {
                throw ChatFailure("Cannot decode this image.")
            }
            file.data = [try jpeg(thumb)]
        case .video, .audio:
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0 else { throw ChatFailure("This clip has no readable duration.") }
            if kind == .video {
                let frames = AVAssetImageGenerator(asset: asset)
                frames.maximumSize = CGSize(width: 768, height: 768)
                frames.appliesPreferredTrackTransform = true
                frames.requestedTimeToleranceBefore = .zero
                frames.requestedTimeToleranceAfter = .zero
                for i in 0..<4 {
                    let time = CMTime(seconds: seconds * (Double(i) + 0.5) / 4, preferredTimescale: 600)
                    file.data.append(try jpeg(try await frames.image(at: time).image))
                }
            } else {
                guard seconds <= 30, let track = try await asset.loadTracks(withMediaType: .audio).first else {
                    throw ChatFailure("Choose a sound clip up to 30 seconds long.")
                }
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
                guard reader.canAdd(output) else { throw ChatFailure("This audio format can’t be decoded.") }
                reader.add(output)
                guard reader.startReading() else { throw ChatFailure("Couldn’t read audio.") }
                var pcm = Data()
                while let sample = output.copyNextSampleBuffer() {
                    guard let block = CMSampleBufferGetDataBuffer(sample) else { throw ChatFailure("Incomplete audio.") }
                    let count = CMBlockBufferGetDataLength(block)
                    guard pcm.count + count <= 960000 else { throw ChatFailure("Choose a clip of up to 30 seconds.") }
                    let start = pcm.count
                    pcm.count += count
                    let code = pcm.withUnsafeMutableBytes {
                        CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!.advanced(by: start))
                    }
                    guard code == noErr else { throw ChatFailure("Couldn’t decode this audio track.") }
                }
                guard reader.status == .completed, !pcm.isEmpty else { throw ChatFailure("Couldn’t read this audio track.") }
                file.data = [pcm]
            }
        }
        return file
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.83]) else {
            throw ChatFailure("Couldn’t prepare the image.")
        }
        return data
    }
}
