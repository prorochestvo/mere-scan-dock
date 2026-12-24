#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
#endif
import Network
import dnssd
import Foundation

final class BonjourChannel: NSObject, FlutterStreamHandler {
  private let methodName = "dev.seilbekskindirov.merescandock/bonjour"
  private let eventName = "dev.seilbekskindirov.merescandock/bonjour/events"
  private let queue = DispatchQueue(label: "dev.seilbekskindirov.merescandock.bonjour")
  private var sink: FlutterEventSink?
  private var searchId: Int?
  private var browsers: [NWBrowser] = []
  private var resolutions: [DNSServiceRef] = []
  private var resolutionContexts: [Int: UnsafeMutableRawPointer] = [:]
  private var serviceKeys: [String: Set<String>] = [:]
  private var resolveTimers: [Int: DispatchSourceTimer] = [:]
  private var nextResolution = 0
  #if os(iOS)
  private var backgroundObserver: NSObjectProtocol?
  #endif

  func register(messenger: FlutterBinaryMessenger) {
    let methods = FlutterMethodChannel(name: methodName, binaryMessenger: messenger)
    methods.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterError(code: "closed", message: nil, details: nil)); return }
      guard let arguments = call.arguments as? [String: Any],
            let id = arguments["search"] as? Int else {
        result(FlutterError(code: "arguments", message: "Missing search id", details: nil))
        return
      }
      switch call.method {
      case "start": self.start(id: id); result(nil)
      case "stop": self.stop(id: id); result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    FlutterEventChannel(name: eventName, binaryMessenger: messenger).setStreamHandler(self)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    sink = nil
    stop(id: searchId)
    return nil
  }

  private func emit(_ event: [String: Any], id: Int) {
    guard searchId == id else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      var value = event
      value["search"] = id
      self.sink?(value)
    }
  }

  private func start(id: Int) {
    queue.sync {
      stopOnQueue(id: searchId)
      searchId = id
      beginOnQueue(id: id)
    }
  }

  private func beginOnQueue(id: Int) {
    for type in ["_uscan._tcp", "_uscans._tcp"] {
      let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
      browser.stateUpdateHandler = { [weak self] state in
        guard let self, self.searchId == id else { return }
        switch state {
        case .failed:
          self.emit(["type": "failed"], id: id)
        case .waiting(let error):
          if case .dns(let code) = error, code == -65570 {
            self.emit(["type": "denied"], id: id)
          }
        default: break
        }
      }
      browser.browseResultsChangedHandler = { [weak self] results, _ in
        guard let self, self.searchId == id else { return }
        let currentKeys = Set(results.compactMap { result -> String? in
          guard case .service(let name, let serviceType, let domain, let interface) = result.endpoint else { return nil }
          return "\(name)|\(serviceType)|\(domain)|\(interface?.index ?? 0)"
        })
        self.serviceKeys[type] = (self.serviceKeys[type] ?? []).intersection(currentKeys)
        for result in results {
          guard case .service(let name, let serviceType, let domain, let interface) = result.endpoint else { continue }
          let key = "\(name)|\(serviceType)|\(domain)|\(interface?.index ?? 0)"
          guard self.serviceKeys[type, default: []].insert(key).inserted else { continue }
          self.resolve(name: name, type: serviceType, domain: domain,
                       interface: UInt32(interface?.index ?? 0), id: id)
        }
      }
      browsers.append(browser)
      browser.start(queue: queue)
    }
    #if os(iOS)
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self, self.searchId == id else { return }
      self.emit(["type": "background"], id: id)
      self.stop(id: id)
    }
    #endif
  }

  private func resolve(name: String, type: String, domain: String,
                       interface: UInt32, id: Int) {
    nextResolution += 1
    let token = nextResolution
    var reference: DNSServiceRef?
    let context = BonjourResolveContext(owner: self, id: id, token: token,
                                        name: name, type: type, interface: interface)
    let pointer = Unmanaged.passRetained(context).toOpaque()
    let callback: DNSServiceResolveReply = bonjourResolveCallback
    let status: DNSServiceErrorType = DNSServiceResolve(
      &reference, DNSServiceFlags(0), interface, name as String, type as String,
      domain as String, callback, pointer)
    let noError = DNSServiceErrorType(kDNSServiceErr_NoError)
    guard status == noError, let reference = reference else {
      Unmanaged<BonjourResolveContext>.fromOpaque(pointer).release()
      return
    }
    DNSServiceSetDispatchQueue(reference, queue)
    resolutions.append(reference)
    resolutionContexts[token] = pointer
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 3)
    timer.setEventHandler { [weak self] in self?.finishResolution(reference, token: token) }
    resolveTimers[token] = timer
    timer.resume()
  }

  fileprivate func resolved(_ context: BonjourResolveContext, host: String, port: Int) {
    guard searchId == context.id else { return }
    emit(["type": "found", "name": context.name, "host": host,
          "port": port, "service": context.type, "interface": context.interface], id: context.id)
  }

  private func finishResolution(_ ref: DNSServiceRef, token: Int) {
    resolveTimers.removeValue(forKey: token)?.cancel()
    DNSServiceRefDeallocate(ref)
    resolutions.removeAll { $0 == ref }
    if let context = resolutionContexts.removeValue(forKey: token) {
      Unmanaged<BonjourResolveContext>.fromOpaque(context).release()
    }
  }

  private func stop(id: Int?) {
    queue.sync { stopOnQueue(id: id) }
  }

  private func stopOnQueue(id: Int?) {
    if let id, searchId != id { return }
    browsers.forEach { $0.cancel() }
    browsers.removeAll()
    resolutions.forEach { DNSServiceRefDeallocate($0) }
    resolutions.removeAll()
    resolutionContexts.values.forEach {
      Unmanaged<BonjourResolveContext>.fromOpaque($0).release()
    }
    resolutionContexts.removeAll()
    serviceKeys.removeAll()
    resolveTimers.values.forEach { $0.cancel() }
    resolveTimers.removeAll()
    searchId = nil
    #if os(iOS)
    if let backgroundObserver {
      NotificationCenter.default.removeObserver(backgroundObserver)
      self.backgroundObserver = nil
    }
    #endif
  }
}

private final class BonjourResolveContext {
  let owner: BonjourChannel
  let id: Int
  let token: Int
  let name: String
  let type: String
  let interface: UInt32
  init(owner: BonjourChannel, id: Int, token: Int, name: String,
       type: String, interface: UInt32) {
    self.owner = owner; self.id = id; self.token = token
    self.name = name; self.type = type; self.interface = interface
  }
}

private func bonjourResolveCallback(_ ref: DNSServiceRef?, _ flags: DNSServiceFlags,
                                   _ interface: UInt32, _ error: DNSServiceErrorType,
                                   _ fullname: UnsafePointer<CChar>?,
                                   _ hosttarget: UnsafePointer<CChar>?, _ port: UInt16,
                                   _ txtLen: UInt16, _ txtRecord: UnsafePointer<UInt8>?,
                                   _ context: UnsafeMutableRawPointer?) {
  guard let context else { return }
  let box = Unmanaged<BonjourResolveContext>.fromOpaque(context).takeUnretainedValue()
  if error == DNSServiceErrorType(kDNSServiceErr_NoError), let hosttarget {
    box.owner.resolved(box, host: String(cString: hosttarget), port: Int(UInt16(bigEndian: port)))
  }
}

