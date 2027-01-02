import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Limits are conservative estimates of owned raster/encoded storage, not RSS.
enum CaptureBudget {
  static let maxPixels = 65_000_000
  static let maxDimension = 32_768
  static let maxFrameBytes = maxPixels * 4
  static let maxEncodedBytes = 272 * 1024 * 1024
  static let maxWorkingBytes = 512 * 1024 * 1024
  static let maxPreviewBytes = 512 * 1024 * 1024
  static let maxPreviewCount = 8

  static func bytes(width: Int, height: Int, bytesPerPixel: Int = 4) -> Int? {
    guard width > 0, height > 0, width <= maxDimension, height <= maxDimension,
      height <= maxPixels / width, bytesPerPixel > 0,
      bytesPerPixel <= maxFrameBytes / (width * height)
    else { return nil }
    return width * height * bytesPerPixel
  }

  static func bytes(_ image: CGImage) -> Int? {
    guard let rgba = bytes(width: image.width, height: image.height),
      image.bytesPerRow <= maxFrameBytes / image.height
    else { return nil }
    return max(rgba, image.bytesPerRow * image.height)
  }

  // Reserve one decoded backing plus one display/render representation and the
  // possible retained PNG provider. No assumption is made about AppKit caching.
  static func previewBytes(_ image: CGImage, encoded: Int = 0) -> Int? {
    guard let decoded = bytes(image), encoded >= 0, encoded <= maxEncodedBytes else { return nil }
    return 2 * decoded + encoded
  }

  static func remainingPreviewBytes(_ costs: [Int]) -> Int? {
    guard costs.count < maxPreviewCount else { return nil }
    var remaining = maxPreviewBytes
    for cost in costs {
      guard cost >= 0, cost <= remaining else { return nil }
      remaining -= cost
    }
    return remaining > 0 ? remaining : nil
  }

  static func independentCopy(_ image: CGImage, cropping rect: CGRect) -> CGImage? {
    // A cropped CGImage retains its original backing. Copy the small slice into
    // a fresh bitmap before inserting it into the retained strip.
    guard let crop = image.cropping(to: rect),
      let context = bitmap(crop.width, crop.height)
    else { return nil }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    return context.makeImage()
  }
}

enum CaptureStop: Equatable { case user, timedOut }

final class CaptureCancellation: @unchecked Sendable {
  private let lock = NSLock()
  private var value: CaptureStop?
  var reason: CaptureStop? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
  func stop(_ reason: CaptureStop) {
    lock.lock()
    defer { lock.unlock() }
    if value == nil { value = reason }
  }
}

/// Owns exactly one subprocess at a time. Await termination without blocking
/// a cooperative Swift task thread. Timers exist only for an active capture.
@MainActor final class CaptureSession {
  let cancellation = CaptureCancellation()
  let previewAllowance: Int
  private var child: Process?

  init(previewAllowance: Int = CaptureBudget.maxPreviewBytes) {
    self.previewAllowance = previewAllowance
  }

  var stopped: Bool { cancellation.reason != nil }

  func stop(_ reason: CaptureStop) {
    cancellation.stop(reason)
    if let child, child.isRunning { child.terminate() }
  }

  func run(_ executable: URL, arguments: [String], timeout: Duration) async -> Bool {
    guard !stopped, child == nil else { return false }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    child = process
    let deadline = Task { [weak self, weak process] in
      do { try await Task.sleep(for: timeout) } catch { return }
      guard let self, let process, self.child === process else { return }
      self.stop(.timedOut)
    }
    defer {
      deadline.cancel()
      child = nil
    }
    let success = await withCheckedContinuation { continuation in
      process.terminationHandler = { finished in
        continuation.resume(returning: finished.terminationReason == .exit
          && finished.terminationStatus == 0)
      }
      do { try process.run() }
      catch {
        process.terminationHandler = nil
        continuation.resume(returning: false)
      }
    }
    return success && !stopped
  }
}

struct CaptureFrame {
  let image: CGImage
  let encodedBytes: Int
  var previewBytes: Int? { CaptureBudget.previewBytes(image, encoded: encodedBytes) }
}

enum CaptureError: Error, Equatable {
  case cancelled, processFailed, readFailed, memoryLimit
}

func readCapture(_ file: URL, previewAllowance: Int?) -> Result<CaptureFrame, CaptureError> {
  guard let encoded = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
    return .failure(.readFailed)
  }
  guard encoded > 0, encoded <= CaptureBudget.maxEncodedBytes else { return .failure(.memoryLimit) }
  // ImageIO can reopen a URL when drawing or re-encoding, even with immediate
  // caching. Keep the bounded PNG bytes alive after capture() deletes the file.
  guard let data = try? Data(contentsOf: file, options: .uncached), data.count == encoded,
    let source = CGImageSourceCreateWithData(data as CFData, nil),
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
    let width = props[kCGImagePropertyPixelWidth] as? Int,
    let height = props[kCGImagePropertyPixelHeight] as? Int
  else { return .failure(.readFailed) }
  // Reject dimensions/estimated decoded size before asking ImageIO to decode.
  let depth = props[kCGImagePropertyDepth] as? Int ?? 8
  guard let decoded = CaptureBudget.bytes(width: width, height: height, bytesPerPixel: depth > 8 ? 8 : 4),
    decoded + encoded <= CaptureBudget.maxWorkingBytes,
    previewAllowance.map({ 2 * decoded + encoded <= $0 }) ?? true
  else { return .failure(.memoryLimit) }

  guard let image = CGImageSourceCreateImageAtIndex(
    source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  else { return .failure(.readFailed) }
  let frame = CaptureFrame(image: image, encodedBytes: encoded)
  guard let actual = CaptureBudget.bytes(image), actual + encoded <= CaptureBudget.maxWorkingBytes,
    let preview = frame.previewBytes,
    previewAllowance.map({ preview <= $0 }) ?? true
  else { return .failure(.memoryLimit) }
  return .success(frame)
}

@MainActor func capture(_ args: [String], session: CaptureSession, timeout: Duration,
                        previewAllowance: Int? = nil) async -> Result<CaptureFrame, CaptureError> {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
  defer { try? FileManager.default.removeItem(at: file) }
  let success = await session.run(URL(fileURLWithPath: "/usr/sbin/screencapture"),
                                  arguments: ["-x"] + args + [file.path], timeout: timeout)
  guard !session.stopped else { return .failure(.cancelled) }
  guard success else { return .failure(.processFailed) }
  let result = await Task.detached { readCapture(file, previewAllowance: previewAllowance) }.value
  return session.stopped ? .failure(.cancelled) : result
}

@MainActor final class WorkGate {
  private(set) var isBusy = false
  func acquire() -> Bool {
    guard !isBusy else { return false }
    isBusy = true
    return true
  }
  func release() { isBusy = false }
}

func encodePNG(_ image: CGImage) -> Data? {
  guard CaptureBudget.bytes(image) != nil else { return nil }
  let data = NSMutableData()
  guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
  else { return nil }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination), data.length <= CaptureBudget.maxEncodedBytes
  else { return nil }
  return data as Data
}
