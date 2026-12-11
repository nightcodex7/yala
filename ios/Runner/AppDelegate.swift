import Flutter
import LocalAuthentication
import Network
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let securityChannelName = "com.nightcode.luci/app_security"
  private static let biometricChannelName = "com.nightcode.luci/biometric_guard"
  private static let networkInfoChannelName = "com.nightcode.luci/network_info"
  private static let localNetworkChannelName = "com.nightcode.luci/local_network_permission"
  private static let sshKeyImportChannelName = "com.nightcode.luci/ssh_key_import"
  private static let flagSecurePrefsKey = "yala_flag_secure_enabled"

  private var securityChannel: FlutterMethodChannel?
  private var biometricChannel: FlutterMethodChannel?
  private var networkInfoChannel: FlutterMethodChannel?
  private var localNetworkChannel: FlutterMethodChannel?
  private var sshKeyImportChannel: FlutterMethodChannel?
  private var activeKeyImports: [String: SshKeyImportSession] = [:]
  private var activeLocalNetworkProbes: [String: LocalNetworkDiagnosticProbe] = [:]
  private var observers: [NSObjectProtocol] = []
  private var isScreenSecurityEnabled = false

  private weak var securedWindow: UIWindow?
  private weak var originalFlutterSuperlayer: CALayer?
  private var secureTextField: UITextField?
  private var privacyShieldView: UIView?
  private var captureTraitRegistration: Any?
  private var isSceneCaptured = false
  private var isSceneDeactivated = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()
    let secChannel = FlutterMethodChannel(
      name: Self.securityChannelName,
      binaryMessenger: messenger
    )
    securityChannel = secChannel

    let bioChannel = FlutterMethodChannel(
      name: Self.biometricChannelName,
      binaryMessenger: messenger
    )
    biometricChannel = bioChannel

    isScreenSecurityEnabled = UserDefaults.standard.bool(forKey: Self.flagSecurePrefsKey)
    registerLifecycleAndCaptureObservers()

    secChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(false)
        return
      }
      switch call.method {
      case "setFlagSecureEnabled":
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? false
        UserDefaults.standard.set(enabled, forKey: Self.flagSecurePrefsKey)
        DispatchQueue.main.async {
          self.isScreenSecurityEnabled = enabled
          self.syncScreenSecurityOnActiveWindow()
          result(true)
        }
      case "isFlagSecureEnabled":
        DispatchQueue.main.async {
          result(self.isScreenSecurityEnabled)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    bioChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "checkBiometricAvailability":
        result(self.checkBiometricAvailabilityNative())
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let netChannel = FlutterMethodChannel(
      name: Self.networkInfoChannelName,
      binaryMessenger: messenger
    )
    networkInfoChannel = netChannel
    netChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        DispatchQueue.main.async { result(nil) }
        return
      }
      switch call.method {
      case "getActiveLanInfo":
        let info = self.getActiveLanInfoNative()
        DispatchQueue.main.async {
          result(info)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let localNetChannel = FlutterMethodChannel(
      name: Self.localNetworkChannelName,
      binaryMessenger: messenger
    )
    localNetworkChannel = localNetChannel
    localNetChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        DispatchQueue.main.async { result(nil) }
        return
      }
      switch call.method {
      case "openAppSettings":
        DispatchQueue.main.async {
          guard let url = URL(string: UIApplication.openSettingsURLString) else {
            result(false)
            return
          }
          UIApplication.shared.open(url, options: [:]) { opened in
            result(opened)
          }
        }
      case "diagnoseLocalNetworkAccess":
        let args = call.arguments as? [String: Any]
        let probeId = (args?["probeId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? UUID().uuidString
        let host = (args?["host"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPort = args?["port"] as? Int ?? 22
        let rawTimeoutMs = args?["timeoutMs"] as? Int ?? 1200
        self.diagnoseLocalNetworkAccessNative(
          probeId: probeId,
          host: host,
          port: rawPort,
          timeoutMs: rawTimeoutMs,
          completion: result
        )
      case "cancelLocalNetworkDiagnostic":
        let args = call.arguments as? [String: Any]
        let probeId = (args?["probeId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        DispatchQueue.main.async { [weak self] in
          self?.activeLocalNetworkProbes[probeId]?.cancel()
          result(true)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let keyImportChannel = FlutterMethodChannel(
      name: Self.sshKeyImportChannelName,
      binaryMessenger: messenger
    )
    sshKeyImportChannel = keyImportChannel
    keyImportChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        DispatchQueue.main.async {
          result(["status": "failure", "errorMessage": "Application delegate unavailable."])
        }
        return
      }
      switch call.method {
      case "pickAndReadPrivateKey":
        let args = call.arguments as? [String: Any]
        let attemptId = (args?["attemptId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? UUID().uuidString
        let maxBytes = max(1024, args?["maxBytes"] as? Int ?? (256 * 1024))
        DispatchQueue.main.async { [weak self] in
          guard let self = self else {
            result(["status": "cancelled"])
            return
          }
          self.activeKeyImports[attemptId]?.cancel()
          let session = SshKeyImportSession(
            attemptId: attemptId,
            maxBytes: maxBytes,
            presenterProvider: { [weak self] in self?.topmostViewControllerForPresentation() },
            result: result
          ) { [weak self] finishedId in
            DispatchQueue.main.async {
              self?.activeKeyImports.removeValue(forKey: finishedId)
            }
          }
          self.activeKeyImports[attemptId] = session
          session.presentPicker()
        }
      case "cancelImport":
        let args = call.arguments as? [String: Any]
        let attemptId = (args?["attemptId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        DispatchQueue.main.async { [weak self] in
          self?.activeKeyImports[attemptId]?.cancel()
          result(true)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    DispatchQueue.main.async { [weak self] in
      self?.syncScreenSecurityOnActiveWindow()
    }
  }

  deinit {
    for token in observers {
      NotificationCenter.default.removeObserver(token)
    }
    observers.removeAll()
  }

  private func registerLifecycleAndCaptureObservers() {
    guard observers.isEmpty else { return }
    let center = NotificationCenter.default

    observers.append(
      center.addObserver(
        forName: UIScene.willDeactivateNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.isSceneDeactivated = true
        self?.updatePrivacyShieldVisibility()
      }
    )

    observers.append(
      center.addObserver(
        forName: UIScene.didEnterBackgroundNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.isSceneDeactivated = true
        self?.updatePrivacyShieldVisibility()
      }
    )

    observers.append(
      center.addObserver(
        forName: UIScene.didActivateNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.isSceneDeactivated = false
        self?.syncScreenSecurityOnActiveWindow()
      }
    )

    observers.append(
      center.addObserver(
        forName: UIScene.willEnterForegroundNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        self?.isSceneDeactivated = false
        self?.syncScreenSecurityOnActiveWindow()
      }
    )
  }

  private func activeWindowScene() -> UIWindowScene? {
    let windowScenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    return windowScenes.first(where: { $0.activationState == .foregroundActive })
      ?? windowScenes.first(where: { $0.activationState == .foregroundInactive })
      ?? windowScenes.first
  }

  private func activeKeyWindow() -> UIWindow? {
    guard let scene = activeWindowScene() else { return nil }
    if let key = scene.keyWindow {
      return key
    }
    return scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
  }

  private func syncScreenSecurityOnActiveWindow() {
    guard let window = activeKeyWindow() else { return }

    if isScreenSecurityEnabled {
      ensureCaptureObserver(on: window)
      attachSecureContainerIfNeeded(on: window)
      if #available(iOS 17.0, *) {
        isSceneCaptured = window.traitCollection.sceneCaptureState == .active
      }
    } else {
      isSceneCaptured = false
      detachSecureContainerIfNeeded()
      captureTraitRegistration = nil
    }

    updatePrivacyShieldVisibility()
  }

  private func ensureCaptureObserver(on window: UIWindow) {
    if #available(iOS 17.0, *) {
      if captureTraitRegistration == nil || securedWindow !== window {
        captureTraitRegistration = window.registerForTraitChanges(
          [UITraitSceneCaptureState.self]
        ) { [weak self] (observedWindow: UIWindow, _) in
          guard let self = self else { return }
          self.isSceneCaptured = observedWindow.traitCollection.sceneCaptureState == .active
          self.updatePrivacyShieldVisibility()
        }
      }
    }
  }

  private func attachSecureContainerIfNeeded(on window: UIWindow) {
    if securedWindow === window && secureTextField != nil {
      return
    }
    detachSecureContainerIfNeeded()

    guard let flutterView = window.rootViewController?.view else { return }
    let field = UITextField()
    field.isSecureTextEntry = true
    field.isUserInteractionEnabled = false
    field.backgroundColor = .clear
    field.translatesAutoresizingMaskIntoConstraints = false

    window.insertSubview(field, at: 0)
    NSLayoutConstraint.activate([
      field.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      field.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      field.topAnchor.constraint(equalTo: window.topAnchor),
      field.bottomAnchor.constraint(equalTo: window.bottomAnchor),
    ])
    window.layoutIfNeeded()
    field.layoutIfNeeded()

    let secureLayer: CALayer?
    if #available(iOS 17.0, *) {
      secureLayer = field.layer.sublayers?.last
    } else {
      secureLayer = field.layer.sublayers?.first
    }

    guard let targetSecureLayer = secureLayer else {
      field.removeFromSuperview()
      return
    }

    targetSecureLayer.masksToBounds = false
    originalFlutterSuperlayer = flutterView.layer.superlayer ?? window.layer
    targetSecureLayer.addSublayer(flutterView.layer)
    flutterView.setNeedsLayout()

    securedWindow = window
    secureTextField = field
  }

  private func detachSecureContainerIfNeeded() {
    if let field = secureTextField {
      let restoreWindow = securedWindow ?? activeKeyWindow()
      if let flutterView = restoreWindow?.rootViewController?.view {
        let restoreLayer = originalFlutterSuperlayer ?? restoreWindow?.layer
        if let parentLayer = restoreLayer, flutterView.layer.superlayer !== parentLayer {
          parentLayer.insertSublayer(flutterView.layer, at: 0)
          flutterView.setNeedsLayout()
          restoreWindow?.layoutIfNeeded()
        }
      }
      field.removeFromSuperview()
    }
    secureTextField = nil
    securedWindow = nil
    originalFlutterSuperlayer = nil
  }

  private func updatePrivacyShieldVisibility() {
    let shouldShield = isScreenSecurityEnabled && (isSceneDeactivated || isSceneCaptured)
    if !shouldShield {
      privacyShieldView?.removeFromSuperview()
      privacyShieldView = nil
      return
    }

    guard let window = securedWindow ?? activeKeyWindow() else { return }
    if let existing = privacyShieldView, existing.superview === window {
      window.bringSubviewToFront(existing)
      return
    }

    privacyShieldView?.removeFromSuperview()
    let shield = UIView(frame: window.bounds)
    shield.translatesAutoresizingMaskIntoConstraints = false
    shield.backgroundColor = .systemBackground
    shield.isUserInteractionEnabled = false

    let icon = UIImageView(image: UIImage(systemName: "lock.shield.fill"))
    icon.tintColor = .systemOrange
    icon.contentMode = .scaleAspectFit
    icon.translatesAutoresizingMaskIntoConstraints = false
    shield.addSubview(icon)

    window.addSubview(shield)
    NSLayoutConstraint.activate([
      shield.leadingAnchor.constraint(equalTo: window.leadingAnchor),
      shield.trailingAnchor.constraint(equalTo: window.trailingAnchor),
      shield.topAnchor.constraint(equalTo: window.topAnchor),
      shield.bottomAnchor.constraint(equalTo: window.bottomAnchor),
      icon.centerXAnchor.constraint(equalTo: shield.centerXAnchor),
      icon.centerYAnchor.constraint(equalTo: shield.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 56),
      icon.heightAnchor.constraint(equalToConstant: 56),
    ])
    privacyShieldView = shield
  }

  private func checkBiometricAvailabilityNative() -> [String: Any] {
    let bioContext = LAContext()
    var bioError: NSError?
    let bioSuccess = bioContext.canEvaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      error: &bioError
    )
    let biometryType = bioContext.biometryType

    let ownerContext = LAContext()
    var ownerError: NSError?
    let ownerSuccess = ownerContext.canEvaluatePolicy(
      .deviceOwnerAuthentication,
      error: &ownerError
    )

    let bioCode = bioError?.code
    let ownerCode = ownerError?.code
    let hasPasscode = ownerSuccess

    var hasFace = false
    var hasFingerprint = false
    var hasOptic = false
    if bioSuccess {
      switch biometryType {
      case .faceID:
        hasFace = true
      case .touchID:
        hasFingerprint = true
      default:
        if #available(iOS 17.0, *), biometryType == .opticID {
          hasOptic = true
        }
      }
    }

    let isPermissionDenied =
      bioCode == LAError.biometryNotAvailable.rawValue && biometryType != .none
    let isLockedOut = bioCode == LAError.biometryLockout.rawValue
    let isNotEnrolled = bioCode == LAError.biometryNotEnrolled.rawValue
    let hasHardware =
      bioSuccess || isPermissionDenied || isLockedOut || isNotEnrolled

    let statusCode: String
    if !hasPasscode && ownerCode == LAError.passcodeNotSet.rawValue {
      statusCode = "noCredentialsSet"
    } else if !hasPasscode && !bioSuccess {
      statusCode = "noCredentialsSet"
    } else if bioSuccess {
      statusCode = "success"
    } else if isLockedOut {
      statusCode = "biometricLockout"
    } else if isPermissionDenied {
      statusCode = "biometricHardwareTemporarilyUnavailable"
    } else if hasPasscode {
      statusCode = "deviceCredentialOnly"
    } else {
      statusCode = "noCredentialsSet"
    }

    return [
      "canCheckBiometrics": hasHardware && hasPasscode,
      "isDeviceSupported": hasPasscode || bioSuccess,
      "hasStrong": hasOptic || hasFace || hasFingerprint,
      "hasWeak": false,
      "hasFace": hasFace,
      "hasFingerprint": hasFingerprint,
      "hasEnrolled": bioSuccess,
      "hasDeviceCredential": hasPasscode,
      "statusCode": statusCode,
    ]
  }

  private func getActiveLanInfoNative() -> [String: Any]? {
    var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
      return nil
    }
    defer { freeifaddrs(firstAddr) }

    var lanCandidates: [(name: String, ip: String, prefix: Int?)] = []
    var isCellularActive = false
    var isVpnActive = false

    var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
    while let ifa = cursor?.pointee {
      defer { cursor = ifa.ifa_next }

      let flags = Int32(ifa.ifa_flags)
      let isUp = (flags & IFF_UP) != 0
      let isLoopback = (flags & IFF_LOOPBACK) != 0
      guard isUp && !isLoopback, let addr = ifa.ifa_addr else { continue }

      let family = addr.pointee.sa_family
      let name = String(cString: ifa.ifa_name)
      let lowerName = name.lowercased()

      if lowerName.hasPrefix("ppp") || lowerName.hasPrefix("ipsec") {
        isVpnActive = true
        continue
      }
      if lowerName.hasPrefix("pdp_ip") {
        isCellularActive = true
        continue
      }

      guard family == UInt8(AF_INET) else { continue }

      // Tunnel / virtual interfaces carrying routed non-LAN IPv4 addresses mark VPN
      if lowerName.hasPrefix("utun") || lowerName.hasPrefix("tun") || lowerName.hasPrefix("tap") {
        isVpnActive = true
        continue
      }

      var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(
        addr,
        socklen_t(addr.pointee.sa_len),
        &hostBuf,
        socklen_t(hostBuf.count),
        nil,
        0,
        NI_NUMERICHOST
      ) == 0 else { continue }
      let ip = String(cString: hostBuf)

      var prefixLength: Int?
      if let netmask = ifa.ifa_netmask, netmask.pointee.sa_family == UInt8(AF_INET) {
        netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sinMask in
          let maskValue = UInt32(bigEndian: sinMask.pointee.sin_addr.s_addr)
          prefixLength = maskValue.nonzeroBitCount
        }
      }

      if lowerName.hasPrefix("en") || lowerName.hasPrefix("eth") || lowerName.hasPrefix("wlan") {
        lanCandidates.append((name: name, ip: ip, prefix: prefixLength))
      }
    }

    if lanCandidates.isEmpty {
      if isVpnActive || isCellularActive {
        return [
          "isVpnActive": isVpnActive,
          "isCellularActive": isCellularActive,
        ]
      }
      return nil
    }

    // Deterministic interface selection across concurrent Wi-Fi / Ethernet adapters (`en0` before `en1`, etc.)
    lanCandidates.sort { lhs, rhs in
      if lhs.name != rhs.name {
        return lhs.name < rhs.name
      }
      return lhs.ip < rhs.ip
    }
    let picked = lanCandidates[0]
    var response: [String: Any] = [
      "localIp": picked.ip,
      "interfaceName": picked.name,
      "isVpnActive": isVpnActive,
      "isCellularActive": isCellularActive,
    ]
    if let prefix = picked.prefix {
      response["prefixLength"] = prefix
    }
    return response
  }

  private func topmostViewControllerForPresentation() -> UIViewController? {
    var top = activeKeyWindow()?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func diagnoseLocalNetworkAccessNative(
    probeId: String,
    host: String,
    port: Int,
    timeoutMs: Int,
    completion: @escaping FlutterResult
  ) {
    let lanInfo = getActiveLanInfoNative()
    let isVpnActive = (lanInfo?["isVpnActive"] as? Bool) ?? false
    let isCellularActive = (lanInfo?["isCellularActive"] as? Bool) ?? false

    guard !host.isEmpty,
          let endpointPort = NWEndpoint.Port(rawValue: UInt16(clamping: max(1, min(65535, port)))) else {
      DispatchQueue.main.async {
        completion([
          "status": "unknown",
          "isVpnActive": isVpnActive,
          "isCellularActive": isCellularActive,
        ])
      }
      return
    }

    let clampedTimeoutMs = max(150, min(3000, timeoutMs))
    let probe = LocalNetworkDiagnosticProbe(
      probeId: probeId,
      host: host,
      port: endpointPort,
      timeoutMs: clampedTimeoutMs,
      initialVpnActive: isVpnActive,
      initialCellularActive: isCellularActive,
      completion: completion
    ) { [weak self] finishedId in
      DispatchQueue.main.async {
        self?.activeLocalNetworkProbes.removeValue(forKey: finishedId)
      }
    }
    DispatchQueue.main.async { [weak self] in
      guard let self = self else {
        probe.cancel()
        return
      }
      self.activeLocalNetworkProbes[probeId]?.cancel()
      self.activeLocalNetworkProbes[probeId] = probe
      probe.start()
    }
  }
}

private final class LocalNetworkDiagnosticProbe {
  private let probeId: String
  private let connection: NWConnection
  private let diagQueue: DispatchQueue
  private let timeoutMs: Int
  private let initialVpnActive: Bool
  private let initialCellularActive: Bool
  private let onComplete: (String) -> Void
  private var result: FlutterResult?

  private var finished = false
  private var sawLocalNetworkDenied = false
  private var lastPathSatisfied = false
  private var lastPathViaVpn: Bool
  private var pendingStatus: String?
  private var pendingErrno: Int?
  private var pendingReason: String?
  private var timeoutItem: DispatchWorkItem?

  init(
    probeId: String,
    host: String,
    port: NWEndpoint.Port,
    timeoutMs: Int,
    initialVpnActive: Bool,
    initialCellularActive: Bool,
    completion: @escaping FlutterResult,
    onComplete: @escaping (String) -> Void
  ) {
    self.probeId = probeId
    self.timeoutMs = timeoutMs
    self.initialVpnActive = initialVpnActive
    self.initialCellularActive = initialCellularActive
    self.lastPathViaVpn = initialVpnActive
    self.result = completion
    self.onComplete = onComplete
    self.diagQueue = DispatchQueue(label: "com.nightcode.luci.local_network_diag.\(probeId)")
    self.connection = NWConnection(
      host: NWEndpoint.Host(host),
      port: port,
      using: NWParameters.tcp
    )
  }

  func start() {
    diagQueue.async { [weak self] in
      guard let self = self, !self.finished else { return }

      let work = DispatchWorkItem { [weak self] in
        guard let self = self, !self.finished else { return }
        if self.sawLocalNetworkDenied {
          self.finish(
            self.makePayload(
              status: "denied",
              unsatisfiedReason: self.pendingReason ?? "localNetworkDenied",
              posixErrno: self.pendingErrno
            )
          )
        } else if let status = self.pendingStatus {
          self.finish(
            self.makePayload(
              status: status,
              unsatisfiedReason: self.pendingReason,
              posixErrno: self.pendingErrno
            )
          )
        } else if self.lastPathSatisfied {
          // Path reported `.satisfied`, but TCP handshake never reached `.ready`
          // within budget: classify as endpoint timeout rather than reachable.
          self.finish(
            self.makePayload(
              status: "timeout",
              unsatisfiedReason: self.pendingReason
            )
          )
        } else {
          self.finish(
            self.makePayload(
              status: "unknown",
              unsatisfiedReason: self.pendingReason,
              posixErrno: self.pendingErrno
            )
          )
        }
      }
      self.timeoutItem = work
      self.diagQueue.asyncAfter(
        deadline: .now() + .milliseconds(self.timeoutMs),
        execute: work
      )

      self.connection.pathUpdateHandler = { [weak self] path in
        guard let self = self, !self.finished else { return }
        if path.usesInterfaceType(.other) {
          self.lastPathViaVpn = true
        } else {
          self.lastPathViaVpn = self.initialVpnActive
        }

        if path.status == .satisfied {
          // Path satisfaction means routing/policy allows attempting TCP — it does
          // NOT mean the remote port accepted the connection. Clear any prior
          // transient permission denial and wait for `.ready` or definitive failure.
          self.lastPathSatisfied = true
          if self.sawLocalNetworkDenied {
            self.sawLocalNetworkDenied = false
            if self.pendingStatus == "denied" {
              self.pendingStatus = nil
            }
            if self.pendingReason == "localNetworkDenied" {
              self.pendingReason = nil
            }
          }
          return
        }

        self.lastPathSatisfied = false
        let evaluated = self.inspectPathAndError(path: path, error: nil)
        if let reason = evaluated.reason {
          self.pendingReason = reason
        }
        if let s = evaluated.status {
          self.pendingStatus = s
          if evaluated.isDefinitive {
            self.finish(self.makePayload(status: s, unsatisfiedReason: evaluated.reason))
          }
        }
      }

      self.connection.stateUpdateHandler = { [weak self] state in
        guard let self = self, !self.finished else { return }
        switch state {
        case .ready:
          self.finish(self.makePayload(status: "allowed"))
        case .waiting(let err):
          let evaluated = self.inspectPathAndError(
            path: self.connection.currentPath,
            error: err
          )
          if let reason = evaluated.reason {
            self.pendingReason = reason
          }
          if let code = evaluated.posixErrno {
            self.pendingErrno = code
          }
          if let s = evaluated.status {
            self.pendingStatus = s
            if evaluated.isDefinitive {
              self.finish(
                self.makePayload(
                  status: s,
                  unsatisfiedReason: evaluated.reason,
                  posixErrno: evaluated.posixErrno
                )
              )
            }
          }
        case .failed(let err):
          let evaluated = self.inspectPathAndError(
            path: self.connection.currentPath,
            error: err
          )
          let fallbackStatus: String = self.sawLocalNetworkDenied
            ? "denied"
            : (self.pendingStatus ?? "unknown")
          let resolvedStatus = evaluated.status ?? fallbackStatus
          let resolvedReason = evaluated.reason ?? (resolvedStatus == "denied" ? "localNetworkDenied" : self.pendingReason)
          self.finish(
            self.makePayload(
              status: resolvedStatus,
              unsatisfiedReason: resolvedReason,
              posixErrno: evaluated.posixErrno ?? self.pendingErrno,
              detail: err.localizedDescription
            )
          )
        case .cancelled:
          break
        default:
          break
        }
      }

      self.connection.start(queue: self.diagQueue)
    }
  }

  func cancel() {
    diagQueue.async { [weak self] in
      guard let self = self, !self.finished else { return }
      self.finish(
        self.makePayload(
          status: "unknown",
          unsatisfiedReason: self.pendingReason,
          posixErrno: self.pendingErrno,
          cancelled: true
        )
      )
    }
  }

  private func makePayload(
    status: String,
    unsatisfiedReason: String? = nil,
    posixErrno: Int? = nil,
    detail: String? = nil,
    cancelled: Bool = false
  ) -> [String: Any] {
    var payload: [String: Any] = [
      "status": status,
      "isVpnActive": lastPathViaVpn || initialVpnActive,
      "isCellularActive": initialCellularActive,
    ]
    if cancelled {
      payload["cancelled"] = true
    }
    if let reason = unsatisfiedReason {
      payload["unsatisfiedReason"] = reason
    }
    if let code = posixErrno {
      payload["posixErrno"] = code
    }
    if let detail = detail {
      payload["detail"] = detail
    }
    return payload
  }

  private func inspectPathAndError(path: NWPath?, error: NWError?) -> (
    status: String?,
    reason: String?,
    posixErrno: Int?,
    isDefinitive: Bool
  ) {
    var reasonName: String?
    if let path = path {
      if path.usesInterfaceType(.other) {
        lastPathViaVpn = true
      }
      if #available(iOS 14.2, *) {
        switch path.unsatisfiedReason {
        case .localNetworkDenied:
          sawLocalNetworkDenied = true
          reasonName = "localNetworkDenied"
          if error == nil {
            return ("denied", reasonName, nil, false)
          }
        case .wifiDenied:
          reasonName = "wifiDenied"
          if error == nil {
            return ("hostUnreachable", reasonName, nil, true)
          }
        case .cellularDenied:
          reasonName = "cellularDenied"
          if error == nil {
            return ("hostUnreachable", reasonName, nil, true)
          }
        case .notAvailable:
          reasonName = "notAvailable"
        @unknown default:
          reasonName = "unknown"
        }
      }
    }

    if let error = error {
      switch error {
      case .posix(let code):
        let errnoVal = Int(code.rawValue)
        switch code {
        case .ECONNREFUSED:
          return ("connectionRefused", reasonName, errnoVal, true)
        case .ETIMEDOUT:
          return ("timeout", reasonName, errnoVal, true)
        case .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN:
          let pathViaVpn = (path?.usesInterfaceType(.other) ?? false) || initialVpnActive
          return (
            pathViaVpn ? "vpnRoutingFailure" : "hostUnreachable",
            reasonName,
            errnoVal,
            true
          )
        case .EPERM, .EACCES:
          if sawLocalNetworkDenied {
            return ("denied", reasonName ?? "localNetworkDenied", errnoVal, false)
          }
          // Generic socket permission failure without `.localNetworkDenied`:
          // remain distinct from Local Network denial.
          return ("permissionDenied", reasonName, errnoVal, false)
        default:
          return ("unknown", reasonName, errnoVal, false)
        }
      default:
        return ("unknown", reasonName, nil, false)
      }
    }

    return (nil, reasonName, nil, false)
  }

  private func finish(_ payload: [String: Any]) {
    guard !finished else { return }
    finished = true
    timeoutItem?.cancel()
    timeoutItem = nil
    connection.stateUpdateHandler = nil
    connection.pathUpdateHandler = nil
    connection.betterPathUpdateHandler = nil
    connection.viabilityUpdateHandler = nil
    connection.cancel()
    let callback = result
    result = nil
    let probeKey = probeId
    let completionHook = onComplete
    DispatchQueue.main.async {
      callback?(payload)
      completionHook(probeKey)
    }
  }
}

private final class SshKeyImportSession: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private let attemptId: String
  private let maxBytes: Int
  private let presenterProvider: () -> UIViewController?
  private let onFinished: (String) -> Void
  private let stateLock = NSLock()

  private var result: FlutterResult?
  private var isCancelled = false
  private var isCompleted = false
  private weak var presentedPicker: UIDocumentPickerViewController?
  private var activeCoordinator: NSFileCoordinator?

  init(
    attemptId: String,
    maxBytes: Int,
    presenterProvider: @escaping () -> UIViewController?,
    result: @escaping FlutterResult,
    onFinished: @escaping (String) -> Void
  ) {
    self.attemptId = attemptId
    self.maxBytes = maxBytes
    self.presenterProvider = presenterProvider
    self.result = result
    self.onFinished = onFinished
  }

  func presentPicker() {
    if isCancelledSnapshot() {
      finishOnce(["status": "cancelled"])
      return
    }
    guard let presenter = presenterProvider() else {
      finishOnce([
        "status": "failure",
        "errorMessage": "Unable to open Files document picker.",
      ])
      return
    }
    let picker = UIDocumentPickerViewController(
      forOpeningContentTypes: [UTType.item],
      asCopy: false
    )
    picker.allowsMultipleSelection = false
    picker.delegate = self
    picker.presentationController?.delegate = self

    stateLock.lock()
    if isCancelled || isCompleted {
      stateLock.unlock()
      finishOnce(["status": "cancelled"])
      return
    }
    presentedPicker = picker
    stateLock.unlock()

    presenter.present(picker, animated: true)
  }

  func cancel() {
    stateLock.lock()
    if isCancelled {
      stateLock.unlock()
      return
    }
    isCancelled = true
    let coordinator = activeCoordinator
    let picker = presentedPicker
    presentedPicker = nil
    stateLock.unlock()

    coordinator?.cancel()
    DispatchQueue.main.async {
      if let picker = picker, picker.presentingViewController != nil {
        picker.dismiss(animated: true)
      }
    }
    finishOnce(["status": "cancelled"])
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    stateLock.lock()
    presentedPicker = nil
    let cancelled = isCancelled || isCompleted
    stateLock.unlock()

    if cancelled {
      finishOnce(["status": "cancelled"])
      return
    }
    guard let url = urls.first else {
      finishOnce(["status": "cancelled"])
      return
    }

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let self = self else { return }
      let payload = self.readDocumentBounded(url: url)
      self.finishOnce(payload)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    stateLock.lock()
    presentedPicker = nil
    stateLock.unlock()
    finishOnce(["status": "cancelled"])
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    stateLock.lock()
    presentedPicker = nil
    stateLock.unlock()
    finishOnce(["status": "cancelled"])
  }

  private func isCancelledSnapshot() -> Bool {
    stateLock.lock()
    let cancelled = isCancelled || isCompleted
    stateLock.unlock()
    return cancelled
  }

  private func readDocumentBounded(url: URL) -> [String: Any] {
    let didStartScoped = url.startAccessingSecurityScopedResource()
    defer {
      if didStartScoped {
        url.stopAccessingSecurityScopedResource()
      }
    }

    if isCancelledSnapshot() {
      return ["status": "cancelled"]
    }

    let coordinator = NSFileCoordinator(filePresenter: nil)
    stateLock.lock()
    if isCancelled || isCompleted {
      stateLock.unlock()
      return ["status": "cancelled"]
    }
    activeCoordinator = coordinator
    stateLock.unlock()

    defer {
      stateLock.lock()
      if activeCoordinator === coordinator {
        activeCoordinator = nil
      }
      stateLock.unlock()
    }

    var coordError: NSError?
    var payload: [String: Any]?
    coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { readURL in
      if self.isCancelledSnapshot() {
        payload = ["status": "cancelled"]
        return
      }
      do {
        let values = try readURL.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values.isDirectory == true {
          payload = [
            "status": "failure",
            "errorMessage": "Selected item is a folder, not a private key file.",
          ]
          return
        }
        if let reportedSize = values.fileSize, reportedSize > self.maxBytes {
          payload = ["status": "tooLarge"]
          return
        }

        let handle = try FileHandle(forReadingFrom: readURL)
        defer {
          try? handle.close()
        }

        let limitPlusOne = self.maxBytes + 1
        var collected = Data()
        while collected.count < limitPlusOne {
          if self.isCancelledSnapshot() {
            payload = ["status": "cancelled"]
            return
          }
          let toRead = min(16384, limitPlusOne - collected.count)
          let chunk = try handle.read(upToCount: toRead)
          guard let data = chunk, !data.isEmpty else {
            break
          }
          collected.append(data)
          if collected.count > self.maxBytes {
            payload = ["status": "tooLarge"]
            return
          }
        }

        if self.isCancelledSnapshot() {
          payload = ["status": "cancelled"]
          return
        }
        if collected.isEmpty {
          payload = ["status": "empty"]
          return
        }
        payload = [
          "status": "success",
          "bytes": FlutterStandardTypedData(bytes: collected),
        ]
      } catch {
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSUserCancelledError {
          payload = ["status": "cancelled"]
        } else {
          payload = [
            "status": "failure",
            "errorMessage": error.localizedDescription,
          ]
        }
      }
    }

    if isCancelledSnapshot() {
      return ["status": "cancelled"]
    }
    if let payload = payload {
      return payload
    }
    if let nsErr = coordError {
      if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSUserCancelledError {
        return ["status": "cancelled"]
      }
      return [
        "status": "failure",
        "errorMessage": nsErr.localizedDescription,
      ]
    }
    return [
      "status": "failure",
      "errorMessage": "Selected private key file could not be read.",
    ]
  }

  private func finishOnce(_ payload: [String: Any]) {
    stateLock.lock()
    if isCompleted {
      stateLock.unlock()
      return
    }
    isCompleted = true
    let callback = result
    result = nil
    activeCoordinator = nil
    stateLock.unlock()

    let id = attemptId
    let completionHook = onFinished
    DispatchQueue.main.async {
      callback?(payload)
      completionHook(id)
    }
  }
}
