import UIKit
import SwiftUI
import CryptoKit
import Intents
import SideStoreSupport

@objc class AppDelegate: UIResponder, UIApplicationDelegate {
        
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? ) -> Bool {
        // Register the handler for the built-in SideStore's automatic
        // refresh task. iOS wakes the host app (never the guest) when a
        // BGProcessingTask fires, and the handler must be registered
        // before launch finishes.
        SideStoreAutomaticRefreshBridge.registerBackgroundTaskHandler()

        application.shortcutItems = nil
        UserDefaults.standard.removeObject(forKey: "LCNeedToAcquireJIT")
        
        NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            // Fix launching app if user opens JIT waiting dialog and kills the app. Won't trigger normally.
            if DataManager.shared.model.isJITModalOpen && !UserDefaults.standard.bool(forKey: "LCKeepSelectedWhenQuit"){
                UserDefaults.standard.removeObject(forKey: "selected")
                UserDefaults.standard.removeObject(forKey: "selectedContainer")
            }
        }
        
        // allow new scene pop up as a new fullscreen window
        method_exchangeImplementations(
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.requestSceneSessionActivation(_ :userActivity:options:errorHandler:)))!,
            class_getInstanceMethod(UIApplication.self, #selector(UIApplication.hook_requestSceneSessionActivation(_:userActivity:options:errorHandler:)))!)

        // remove symbol caches if user upgraded iOS
        if let lastIOSBuildVersion = LCUtils.appGroupUserDefault.string(forKey: "LCLastIOSBuildVersion"),
           let currentVersion = UIDevice.current.buildVersion,
           lastIOSBuildVersion == currentVersion {
            
        } else {
            LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
            LCUtils.appGroupUserDefault.setValue(UIDevice.current.buildVersion, forKey: "LCLastIOSBuildVersion")
        }
        
        return true
    }
    
    // SideStore source downloads run on a background URLSession created
    // inside the guest; nsurlsessiond registers it under the host, so
    // when a download finishes while everything is killed the system
    // wakes us, not the guest. Recreate the session with the same
    // identifier and move finished files into the shared app-group
    // cache SideStore checks on its next download attempt.
    // needs proper testing on device (kill-and-reopen recovery).
    private var backgroundDownloadCompletionHandlers: [String: () -> Void] = [:]
    private lazy var backgroundDownloadReceivers: [String: BackgroundDownloadReceiver] = [
        BackgroundDownloadReceiver.sessionIdentifier: makeReceiver(
            identifier: BackgroundDownloadReceiver.sessionIdentifier, filePrefix: ""),
        // LiveContainer's own URL-install downloads (DownloadHelper).
        DownloadHelper.sessionIdentifier: makeReceiver(
            identifier: DownloadHelper.sessionIdentifier, filePrefix: "lc-"),
    ]

    private func makeReceiver(identifier: String, filePrefix: String) -> BackgroundDownloadReceiver {
        BackgroundDownloadReceiver(sessionIdentifier: identifier, filePrefix: filePrefix) { [weak self] in
            let handler = self?.backgroundDownloadCompletionHandlers.removeValue(forKey: identifier)
            if let handler {
                DispatchQueue.main.async(execute: handler)
            }
        }
    }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard let receiver = backgroundDownloadReceivers[identifier] else {
            completionHandler()
            return
        }
        backgroundDownloadCompletionHandlers[identifier] = completionHandler
        receiver.activate()
    }
    
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
    
    func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
        switch intent {
        case is ViewAppIntent: return ViewAppIntentHandler()
        default:
            return nil
        }
    }
}

class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject { // Make SceneDelegate conform ObservableObject
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        self.window = (scene as? UIWindowScene)?.keyWindow
    }
    
}


@objc extension UIApplication {
    
    func hook_requestSceneSessionActivation(
        _ sceneSession: UISceneSession?,
        userActivity: NSUserActivity?,
        options: UIScene.ActivationRequestOptions?,
        errorHandler: ((any Error) -> Void)? = nil
    ) {
        var newOptions = options
        if newOptions == nil {
            newOptions = UIScene.ActivationRequestOptions()
        }
        newOptions!._setRequestFullscreen(UIScreen.main.bounds == self.keyWindow!.bounds)
        self.hook_requestSceneSessionActivation(sceneSession, userActivity: userActivity, options: newOptions, errorHandler: errorHandler)
    }
    
}

public class ViewAppIntentHandler: NSObject, ViewAppIntentHandling
{
    public func provideAppOptionsCollection(for intent: ViewAppIntent, with completion: @escaping (INObjectCollection<App>?, Error?) -> Void)
    {
        completion(INObjectCollection(items:[]), nil)
    }
}

/// Minimal receiver for SideStore background downloads; see AppDelegate.
final class BackgroundDownloadReceiver: NSObject, URLSessionDownloadDelegate {
    static let sessionIdentifier = "com.SideStore.SideStore.background-download"

    private let identifier: String
    private let filePrefix: String
    private let onFinishEvents: () -> Void
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    init(sessionIdentifier: String, filePrefix: String, onFinishEvents: @escaping () -> Void) {
        self.identifier = sessionIdentifier
        self.filePrefix = filePrefix
        self.onFinishEvents = onFinishEvents
        super.init()
    }

    func activate() {
        _ = session
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Restored tasks may have no originalRequest; SideStore stores
        // the download URL in taskDescription for exactly this case.
        guard let url = downloadTask.originalRequest?.url ?? downloadTask.taskDescription.flatMap(URL.init(string:)),
              let appGroupPath = LCSharedUtils.appGroupPath() else { return }
        // Any non-2xx body is an error page, not an IPA; never cache it.
        if let response = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(response.statusCode) {
            return
        }
        let directory = appGroupPath.appendingPathComponent("BackgroundDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        let destination = directory.appendingPathComponent(filePrefix + hex + ".ipa")
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.moveItem(at: location, to: destination)
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onFinishEvents()
    }
}
