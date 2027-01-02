import Cocoa

func bitmap(_ width: Int, _ height: Int) -> CGContext? {
  guard CaptureBudget.bytes(width: width, height: height) != nil else { return nil }
  return CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
}

// Compare narrow raster copies at full vertical resolution.
struct Rows {
  let pixels: [UInt8]
  let height: Int
  static let stride = 96 * 4
  init?(_ image: CGImage) {
    height = image.height
    guard let c = bitmap(96, height), let data = c.data else { return nil }
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: height))
    pixels = Array(
      UnsafeBufferPointer(
        start: data.assumingMemoryBound(to: UInt8.self), count: height * Self.stride))
  }

  func motion(to next: Rows, expected: Int, cancelled: () -> Bool = { false })
    -> (shift: Int, bottom: Int)?
  {
    guard height == next.height, !cancelled() else { return nil }
    // Ignore stationary sidebars when matching rows at different heights.
    var columns = [Int]()
    for x in Swift.stride(from: 12, to: Self.stride - 12, by: 4) {
      guard !cancelled() else { return nil }
      var changes = 0
      for y in 0..<height {
        let i = y * Self.stride + x
        if abs(Int(pixels[i]) - Int(next.pixels[i]))
          + abs(Int(pixels[i + 1]) - Int(next.pixels[i + 1]))
          + abs(Int(pixels[i + 2]) - Int(next.pixels[i + 2])) > 12
        {
          changes += 1
        }
      }
      if changes >= max(6, height / 60) { columns.append(x) }
    }
    guard columns.count >= 3 else { return nil }
    func error(_ a: Int, _ b: Int) -> Int {
      var sum = 0
      for x in columns {
        let i = a * Self.stride + x
        let j = b * Self.stride + x
        for k in 0..<3 { sum += abs(Int(pixels[i + k]) - Int(next.pixels[j + k])) }
      }
      return sum
    }
    // Zero-shift errors do not depend on the candidate. Reuse them.
    let sameRowError = (0..<height).map { error($0, $0) }
    let moving = (0..<height).filter { sameRowError[$0] > max(50, columns.count * 3) }
    guard moving.count > 12, let first = moving.first, let last = moving.last else { return nil }
    let limit = min(height * 3 / 4, last - first - 10)
    guard limit > 0 else { return nil }
    var best = 0
    var score = Double.infinity
    for shift in 1...limit {
      guard !cancelled() else { return nil }
      var total = 0
      var baseline = 0
      var count = 0
      for i in Swift.stride(from: 0, to: moving.count, by: max(1, moving.count / 100)) {
        let y = moving[i]
        if y + shift > last + 2 || y + shift >= height { continue }
        total += error(y + shift, y)
        baseline += sameRowError[y]
        count += 1
      }
      guard count >= 8 else { continue }
      let s =
        Double(total) / Double(baseline) + 0.03 * Double(abs(expected - shift)) / Double(height)
      if s < score {
        score = s
        best = shift
      }
    }
    guard score < 0.45 else { return nil }
    return (best, height - 1 - last)
  }
}

struct Strip {
  var pieces: [CGImage] = []
  var previous: Rows?
  var height = 0
  var failure = ""
  private(set) var firstEncodedBytes = 0
  let previewAllowance: Int

  init(previewAllowance: Int = CaptureBudget.maxPreviewBytes) {
    self.previewAllowance = previewAllowance
  }

  private var retainedBytes: Int {
    pieces.reduce(firstEncodedBytes) { $0 + (CaptureBudget.bytes($1) ?? CaptureBudget.maxFrameBytes) }
  }

  mutating func append(_ image: CGImage, expected: Int, encodedBytes: Int = 0,
                       cancelled: () -> Bool = { false }) -> Bool {
    failure = "Stopped"
    guard !cancelled() else { return false }
    failure = "Image Memory Limit"
    guard let frameBytes = CaptureBudget.bytes(image),
      encodedBytes >= 0, encodedBytes <= CaptureBudget.maxEncodedBytes,
      retainedBytes + frameBytes + encodedBytes <= CaptureBudget.maxWorkingBytes - 32 * 1024 * 1024
    else { return false }
    failure = "Image Read Failed"
    guard let rows = Rows(image) else { return false }
    if let old = previous, let tail = pieces.last {
      guard tail.width == image.width, old.height == rows.height else {
        failure = "Window Resized"
        return false
      }
      guard let m = old.motion(to: rows, expected: expected, cancelled: cancelled) else {
        if cancelled() { failure = "Stopped"; return false }
        var changes = 0
        for i in Swift.stride(from: 0, to: rows.pixels.count, by: 4) {
          if abs(Int(rows.pixels[i]) - Int(old.pixels[i])) > 6 { changes += 1 }
        }
        failure = changes < rows.height / 2 ? "No Movement" : "No Overlap"
        return false
      }
      guard let output = CaptureBudget.bytes(width: image.width, height: height + m.shift),
        2 * output <= previewAllowance
      else {
        failure = "Image Size Limit"
        return false
      }
      failure = "Stitching Failed"
      guard tail.height > m.bottom,
        let keepBytes = CaptureBudget.bytes(width: tail.width, height: tail.height - m.bottom),
        let addBytes = CaptureBudget.bytes(width: image.width, height: m.bottom + m.shift)
      else { return false }
      // Include both temporary copies before releasing the old piece and full input.
      guard retainedBytes + frameBytes + encodedBytes + keepBytes + addBytes
              <= CaptureBudget.maxWorkingBytes - 32 * 1024 * 1024
      else { failure = "Image Memory Limit"; return false }
      guard let keep = CaptureBudget.independentCopy(
          tail, cropping: CGRect(x: 0, y: 0, width: tail.width, height: tail.height - m.bottom)),
        let add = CaptureBudget.independentCopy(
          image, cropping: CGRect(x: 0, y: image.height - m.bottom - m.shift, width: image.width,
                                   height: m.bottom + m.shift))
      else { return false }
      guard !cancelled() else { failure = "Stopped"; return false }
      pieces[pieces.count - 1] = keep
      pieces.append(add)
      firstEncodedBytes = 0
      height += m.shift
    } else {
      guard let estimate = CaptureBudget.previewBytes(image, encoded: encodedBytes),
        estimate <= previewAllowance
      else { failure = "Image Size Limit"; return false }
      // Preserve the original color space for a one-frame result. On a
      // successful stitch this full image is replaced by an independent crop.
      pieces.append(image)
      firstEncodedBytes = encodedBytes
      height = image.height
    }
    failure = ""
    previous = rows
    return true
  }

  func result() -> CGImage? {
    guard let first = pieces.first else { return nil }
    if pieces.count == 1 { return first }
    guard let output = CaptureBudget.bytes(width: first.width, height: height),
      retainedBytes + output <= CaptureBudget.maxWorkingBytes,
      let c = bitmap(first.width, height)
    else { return nil }
    var y = height
    for p in pieces {
      y -= p.height
      c.draw(p, in: CGRect(x: 0, y: y, width: p.width, height: p.height))
    }
    return c.makeImage()
  }
}
