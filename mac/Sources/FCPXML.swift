import Foundation
import AVFoundation

// 生成达芬奇可导入的 FCPXML 时间线（文件 → 导入 → 时间线）

struct ClipIn {
    let url: URL
    let name: String
}

enum FCPXML {
    struct Rate { let num: Int; let den: Int }   // 每帧时长 = num/den 秒

    struct Info {
        let rate: Rate
        let w: Int
        let h: Int
        let frames: Int
        let hasAudio: Bool
        let channels: Int
        let sampleRate: Int
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func rate(_ fps: Float) -> Rate {
        let f = Double(fps)
        if f <= 1 { return Rate(num: 1, den: 25) }
        let r = f.rounded()
        if abs(f - r) < 0.01 { return Rate(num: 1, den: Int(r)) }
        let n = (f * 1.001).rounded()                 // 23.976 / 29.97 / 59.94
        return Rate(num: 1001, den: Int(n) * 1000)
    }

    static func t(_ frames: Int, _ r: Rate) -> String {
        frames == 0 ? "0s" : "\(frames * r.num)/\(r.den)s"
    }

    static func info(_ url: URL) -> Info? {
        let a = AVURLAsset(url: url)
        guard let vt = a.tracks(withMediaType: .video).first else { return nil }
        let r = rate(vt.nominalFrameRate)
        let sz = vt.naturalSize.applying(vt.preferredTransform)
        let secs = CMTimeGetSeconds(a.duration)
        guard secs.isFinite, secs > 0 else { return nil }
        let frames = Int((secs * Double(r.den) / Double(r.num)).rounded(.down))
        var ch = 2, sr = 48000
        let at = a.tracks(withMediaType: .audio)
        if let t = at.first, let fd = t.formatDescriptions.first {
            let d = fd as! CMAudioFormatDescription
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(d)?.pointee {
                ch = max(1, Int(asbd.mChannelsPerFrame))
                sr = Int(asbd.mSampleRate)
            }
        }
        return Info(rate: r, w: Int(abs(sz.width).rounded()), h: Int(abs(sz.height).rounded()),
                    frames: frames, hasAudio: !at.isEmpty, channels: ch, sampleRate: sr)
    }

    /// 返回 (xml, 读取失败的文件名)。xml 为空表示没有可用片段。
    static func build(title: String, clips: [ClipIn]) -> (String, [String]) {
        var formats: [String: String] = [:]
        var res = "", spine = ""
        var failed: [String] = []
        var nextId = 1
        var seqFormat: String?
        var seqRate: Rate?
        var offset = 0

        for c in clips {
            guard let i = info(c.url) else { failed.append(c.name); continue }
            let key = "\(i.rate.num)/\(i.rate.den)-\(i.w)x\(i.h)"
            let fid: String
            if let f = formats[key] { fid = f } else {
                fid = "r\(nextId)"; nextId += 1; formats[key] = fid
                res += "    <format id=\"\(fid)\" frameDuration=\"\(i.rate.num)/\(i.rate.den)s\" width=\"\(i.w)\" height=\"\(i.h)\"/>\n"
            }
            if seqFormat == nil { seqFormat = fid; seqRate = i.rate }
            let sr = seqRate!
            let aid = "r\(nextId)"; nextId += 1
            let dur = t(i.frames, i.rate)
            let audio = i.hasAudio
                ? " hasAudio=\"1\" audioSources=\"1\" audioChannels=\"\(i.channels)\" audioRate=\"\(i.sampleRate)\"" : ""
            res += "    <asset id=\"\(aid)\" name=\"\(esc(c.name))\" start=\"0s\" duration=\"\(dur)\" hasVideo=\"1\" format=\"\(fid)\"\(audio)>\n"
            res += "      <media-rep kind=\"original-media\" src=\"\(esc(c.url.absoluteString))\"/>\n"
            res += "    </asset>\n"
            spine += "          <asset-clip ref=\"\(aid)\" name=\"\(esc(c.name))\" offset=\"\(t(offset, sr))\" start=\"0s\" duration=\"\(dur)\" format=\"\(fid)\" tcFormat=\"NDF\"/>\n"
            let secs = Double(i.frames * i.rate.num) / Double(i.rate.den)
            offset += Int((secs * Double(sr.den) / Double(sr.num)).rounded())
        }
        guard let sf = seqFormat, let sr = seqRate else { return ("", failed) }

        let xml = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE fcpxml>
<fcpxml version="1.9">
  <resources>
\(res)  </resources>
  <library>
    <event name="速剪坊">
      <project name="\(esc(title))">
        <sequence format="\(sf)" duration="\(t(offset, sr))" tcStart="0s" tcFormat="NDF" audioLayout="stereo" audioRate="48k">
          <spine>
\(spine)          </spine>
        </sequence>
      </project>
    </event>
  </library>
</fcpxml>

"""
        return (xml, failed)
    }
}
