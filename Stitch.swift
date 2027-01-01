import Cocoa

func bitmap(_ width: Int, _ height: Int) -> CGContext? {
  CGContext(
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

  func motion(to next: Rows, expected: Int) -> (shift: Int, bottom: Int)? {
    guard height == next.height else { return nil }
    // Ignore stationary sidebars when matching rows at different heights.
    var columns = [Int]()
    for x in Swift.stride(from: 12, to: Self.stride - 12, by: 4) {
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
    let moving = (0..<height).filter { error($0, $0) > max(50, columns.count * 3) }
    guard moving.count > 12, let first = moving.first, let last = moving.last else { return nil }
    let limit = min(height * 3 / 4, last - first - 10)
    guard limit > 0 else { return nil }
    var best = 0
    var score = Double.infinity
    for shift in 1...limit {
      var total = 0
      var baseline = 0
      var count = 0
      for i in Swift.stride(from: 0, to: moving.count, by: max(1, moving.count / 100)) {
        let y = moving[i]
        if y + shift > last + 2 || y + shift >= height { continue }
        total += error(y + shift, y)
        baseline += error(y, y)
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
  mutating func append(_ image: CGImage, expected: Int) -> Bool {
    failure = "Image Read Failed"
    guard let rows = Rows(image) else { return false }
    if let old = previous, let tail = pieces.last {
      guard tail.width == image.width, old.height == rows.height else {
        failure = "Window Resized"
        return false
      }
      guard let m = old.motion(to: rows, expected: expected) else {
        var changes = 0
        for i in Swift.stride(from: 0, to: rows.pixels.count, by: 4) {
          if abs(Int(rows.pixels[i]) - Int(old.pixels[i])) > 6 { changes += 1 }
        }
        failure = changes < rows.height / 2 ? "No Movement" : "No Overlap"
        return false
      }
      guard (height + m.shift) * image.width < 65_000_000 else {
        failure = "Image Size Limit"
        return false
      }
      failure = "Stitching Failed"
      guard tail.height > m.bottom,
        let keep = tail.cropping(
          to: CGRect(x: 0, y: 0, width: tail.width, height: tail.height - m.bottom)),
        let add = image.cropping(
          to: CGRect(
            x: 0, y: image.height - m.bottom - m.shift, width: image.width,
            height: m.bottom + m.shift))
      else { return false }
      pieces[pieces.count - 1] = keep
      pieces.append(add)
      height += m.shift
    } else {
      pieces.append(image)
      height = image.height
    }
    failure = ""
    previous = rows
    return true
  }
  func result() -> CGImage? {
    guard let first = pieces.first else { return nil }
    if pieces.count == 1 { return first }
    guard let c = bitmap(first.width, height) else { return nil }
    var y = height
    for p in pieces {
      y -= p.height
      c.draw(p, in: CGRect(x: 0, y: y, width: p.width, height: p.height))
    }
    return c.makeImage()
  }
}
