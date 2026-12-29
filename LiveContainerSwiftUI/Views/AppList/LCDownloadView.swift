//
//  LCDownloadView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2025/1/22.
//

import SwiftUI
import UIKit
import CryptoKit

public final class DownloadHelper : ObservableObject {
    /// Fixed background-session identifier. It must stay stable across
    /// launches: with a per-download random identifier iOS cannot hand
    /// the finished transfer back after the process is killed, which is
    /// what broke background downloads. AppDelegate recreates a session
    /// with this same identifier in handleEventsForBackgroundURLSession.
    static let sessionIdentifier = "com.livecontainer.download"

    @Published var downloadProgress : Float = 0.0
    @Published var downloadedSize : Int64 = 0
    @Published var totalSize : Int64 = 0
    @Published var isDownloading = false
    @Published var cancelled = false
    private var downloadTask: URLSessionDownloadTask?
    private var session: URLSession?
    private var continuation: UnsafeContinuation<(), Never>?
    private var currentURL: URL?

    /// Shared cache a finished background download lands in, keyed by
    /// URL hash. The AppDelegate receiver writes here when the download
    /// completes while the process is dead; download() picks it up.
    static func cachedDownloadURL(for url: URL) -> URL? {
        guard let appGroupPath = LCSharedUtils.appGroupPath() else { return nil }
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return appGroupPath
            .appendingPathComponent("BackgroundDownloads", isDirectory: true)
            .appendingPathComponent("lc-" + hex + ".ipa")
    }

    func download(url: URL, to: URL) async throws {
        var ansError: Error? = nil
        currentURL = url

        // A previous attempt may have finished in the background while
        // the process was killed; consume the cached file instead of
        // downloading again.
        if let cached = Self.cachedDownloadURL(for: url),
           FileManager.default.fileExists(atPath: cached.path) {
            await MainActor.run {
                cancelled = false
                downloadProgress = 1
                isDownloading = false
            }
            try? FileManager.default.removeItem(at: to)
            try FileManager.default.moveItem(at: cached, to: to)
            return
        }

        await MainActor.run {
            cancelled = false
            downloadProgress = 0.0
            downloadedSize = 0
            totalSize = 0
            isDownloading = true
        }

        await withUnsafeContinuation { c in
            continuation = c

            let bgConfig = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
            bgConfig.sessionSendsLaunchEvents = true
            bgConfig.isDiscretionary = false
            let session = URLSession(configuration: bgConfig, delegate: DownloadDelegate(progressCallback: { progress, downloaded, total in
                Task{ await MainActor.run {
                    self.downloadProgress = progress
                    self.downloadedSize = downloaded
                    self.totalSize = total
                }}
            }, completeCallback: {tempFileURL, error in
                Task{ await MainActor.run {
                    self.isDownloading = false
                }}
                if let error {
                    print(error)
                    ansError = error
                }
                if let tempFileURL {
                    do {
                        let fm = FileManager.default
                        print(to)
                        try? fm.removeItem(at: to)
                        try fm.moveItem(at: tempFileURL, to: to)
                    } catch {
                        ansError = error
                    }
                }
                if self.continuation != nil {
                    self.continuation = nil
                    // Same-identifier background sessions must not pile
                    // up across downloads; invalidate once finished.
                    self.session?.finishTasksAndInvalidate()
                    self.session = nil
                    c.resume()
                }
            }), delegateQueue: .main)
            self.session = session

            let task = session.downloadTask(with: url)
            // Restored tasks may lose originalRequest; the receiver
            // falls back to taskDescription to key the cache file.
            task.taskDescription = url.absoluteString
            downloadTask = task
            task.resume()
        }
        if let ansError {
            throw ansError
        }
    }

    func cancel() {
        if let continuation {
            continuation.resume()
        }
        cancelled = true
        continuation = nil
        downloadTask?.cancel()
        downloadTask = nil
        session?.invalidateAndCancel()
        session = nil
        if let currentURL, let cached = Self.cachedDownloadURL(for: currentURL) {
            try? FileManager.default.removeItem(at: cached)
        }
        isDownloading = false
    }
}

/// Ring progress shown in place of the "+" toolbar button while an
/// install/download is running, replacing the old modal download popup
/// and the plain loading spinner. Tapping it cancels the download.
final class DownloadRingView: UIView {
    private let trackLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    private let stopLayer = CAShapeLayer()
    var onTap: (() -> Void)?

    /// 0...1, or negative for indeterminate (spinning arc).
    var progress: Float = -1 {
        didSet { updateProgress() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = "lc.download.downloading".loc
        accessibilityTraits = .button

        trackLayer.fillColor = UIColor.clear.cgColor
        trackLayer.strokeColor = UIColor.systemGray4.cgColor
        trackLayer.lineWidth = 2.5
        layer.addSublayer(trackLayer)

        progressLayer.fillColor = UIColor.clear.cgColor
        progressLayer.strokeColor = UIColor.systemBlue.cgColor
        progressLayer.lineWidth = 2.5
        progressLayer.lineCap = .round
        layer.addSublayer(progressLayer)

        stopLayer.fillColor = UIColor.systemBlue.cgColor
        layer.addSublayer(stopLayer)

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        updateProgress()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleTap() { onTap?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rect = bounds.insetBy(dx: 3, dy: 3)
        let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                                radius: min(rect.width, rect.height) / 2,
                                startAngle: -.pi / 2,
                                endAngle: .pi * 1.5,
                                clockwise: true)
        trackLayer.path = path.cgPath
        progressLayer.path = path.cgPath
        let stopSize: CGFloat = 7
        stopLayer.path = UIBezierPath(roundedRect: CGRect(x: bounds.midX - stopSize / 2,
                                                          y: bounds.midY - stopSize / 2,
                                                          width: stopSize, height: stopSize),
                                      cornerRadius: 1.5).cgPath
        updateProgress()
    }

    private func updateProgress() {
        progressLayer.removeAnimation(forKey: "spin")
        if progress < 0 {
            progressLayer.strokeEnd = 0.25
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = CGFloat.pi * 2
            spin.duration = 0.9
            spin.repeatCount = .infinity
            progressLayer.add(spin, forKey: "spin")
        } else {
            progressLayer.strokeEnd = CGFloat(min(max(progress, 0), 1))
        }
    }
}

class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let progressCallback: (Float, Int64, Int64) -> Void
    let completeCallback: (URL?, Error?) -> Void

    init(progressCallback: @escaping (Float, Int64, Int64) -> Void,
         completeCallback: @escaping (URL?, Error?) -> Void) {
        self.progressCallback = progressCallback
        self.completeCallback = completeCallback
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress = totalBytesExpectedToWrite > 0
            ? Float(totalBytesWritten) / Float(totalBytesExpectedToWrite)
            : -1
        progressCallback(progress, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let httpResponse = downloadTask.response as? HTTPURLResponse {
            let statusCode = httpResponse.statusCode
            if (200...299).contains(statusCode) {
                completeCallback(location, nil)
            } else {
                completeCallback(location, NSError(domain: "", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP Error: %lld".localizeWithFormat(statusCode)]))
            }
        } else {
            completeCallback(location, NSError(domain: "", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response".loc]))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            completeCallback(nil, error)
        }
    }
}
