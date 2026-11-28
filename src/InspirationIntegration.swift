import AppKit

let inspirationComponentID = String(repeating: "d1", count: 16)

/// Adds one native host without editing existing widget dictionaries.
func inspirationLayout(_ data: Data?, screenID: String, screen: NSRect) throws -> Data {
    var widgets: [[String: Any]] = []
    if let data {
        guard let values = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        widgets = values
    }
    if widgets.contains(where: { $0["id"] as? String == inspirationComponentID }) { return try JSONSerialization.data(withJSONObject: widgets) }
    let width: CGFloat = 344, height: CGFloat = 359
    let safe = screen.insetBy(dx: 24, dy: 48)
    let occupied = widgets.compactMap { widget -> NSRect? in
        guard widget["screenID"] as? String == screenID,
              let parts = widget["winFrame"] as? [[Double]], parts.count == 2, parts.allSatisfy({ $0.count == 2 }) else { return nil }
        return NSRect(x: parts[0][0], y: parts[0][1], width: parts[1][0], height: parts[1][1])
    }
    var origin = NSPoint(x: safe.minX, y: max(safe.minY, safe.maxY - height))
    search: for y in stride(from: max(safe.minY, safe.maxY - height), through: safe.minY, by: -height - 20) {
        for x in stride(from: safe.minX, through: max(safe.minX, safe.maxX - width), by: width + 20) {
            let frame = NSRect(x: x, y: y, width: width, height: height)
            if !occupied.contains(where: { $0.intersects(frame) }) { origin = frame.origin; break search }
        }
    }
    widgets.append([
        "id": inspirationComponentID, "name": "widget_name_shortcuts", "brief": "widget_brief_shortcuts",
        "type": ["shortcuts": [:] as [String: String]], "needPro": false,
        "size": [["large": [:] as [String: String]]], "currentSize": ["large": [:] as [String: String]],
        "winFrame": [[origin.x, origin.y], [width, height]],
        "screenFrame": [[screen.minX, screen.minY], [screen.width, screen.height]], "screenID": screenID,
        "isPined": false, "isFixed": false
    ])
    return try JSONSerialization.data(withJSONObject: widgets)
}

// Only recover an unambiguous single-display layout. Disconnected multi-display
// layouts remain untouched so reconnecting a display preserves its arrangement.
func recoveredScreenLayout(_ data: Data, screens: [(id: String, frame: CGRect)]) throws -> Data? {
    guard let widgets = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
    guard screens.count == 1, !widgets.isEmpty else { return nil }
    let current = screens[0]
    let ids = Set(widgets.compactMap { $0["screenID"] as? String })
    guard ids.count == 1, let previous = ids.first,
          widgets.allSatisfy({ $0["screenID"] as? String == previous }) else { return nil }
    var result = widgets
    var changed = false
    for i in result.indices {
        guard let saved = result[i]["screenFrame"] as? [[Double]], saved.count == 2,
              saved.allSatisfy({ $0.count == 2 && $0.allSatisfy({ $0.isFinite }) }),
              let window = result[i]["winFrame"] as? [[Double]], window.count == 2,
              window.allSatisfy({ $0.count == 2 && $0.allSatisfy({ $0.isFinite }) }) else { throw CocoaError(.fileReadCorruptFile) }
        let oldFrame = CGRect(x: saved[0][0], y: saved[0][1], width: saved[1][0], height: saved[1][1])
        guard oldFrame.width > 0, oldFrame.height > 0, window[1][0] > 0, window[1][1] > 0 else { throw CocoaError(.fileReadCorruptFile) }
        if previous != current.id || oldFrame != current.frame { changed = true }
        result[i]["screenID"] = current.id
        if oldFrame != current.frame {
            let x = current.frame.minX + (window[0][0] - oldFrame.minX)
            let y = current.frame.minY + (window[0][1] - oldFrame.minY)
            result[i]["winFrame"] = [[min(max(x, current.frame.minX), max(current.frame.minX, current.frame.maxX - window[1][0])), min(max(y, current.frame.minY), max(current.frame.minY, current.frame.maxY - window[1][1]))], window[1]]
            result[i]["screenFrame"] = [[current.frame.minX, current.frame.minY], [current.frame.width, current.frame.height]]
        }
    }
    return changed ? try JSONSerialization.data(withJSONObject: result) : nil
}

private func nativeDisplayID(_ display: CGDirectDisplayID) -> String {
    "\(CGDisplayVendorNumber(display))-\(CGDisplayModelNumber(display))-\(CGDisplaySerialNumber(display))"
}

@_cdecl("WidgetifyClaimPrimaryInstance") public func claimPrimaryInstance() -> Bool {
    guard Bundle.main.bundleIdentifier == "local.widgetify.custom" ||
          Bundle.main.object(forInfoDictionaryKey: "WidgetifyPrimaryInstancePreview") as? Bool == true else { return true }
    let fm = FileManager.default
    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    do { try fm.createDirectory(at: support, withIntermediateDirectories: true) }
    catch { return false }
    let lock = support.appendingPathComponent("Widgetify-primary.lock")
    let fd = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { return false }
    // Retained until process exit. The OS releases it even after a crash.
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
    close(fd)
    return false
}

private func prepareStartupDisplayLayout() {
    var count: UInt32 = 0
    var display: CGDirectDisplayID = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success, count == 1,
          CGGetActiveDisplayList(1, &display, &count) == .success, count == 1 else { return }
    let fm = FileManager.default
    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let file = support.appendingPathComponent("Widgetify/autosaved.widgetlist4")
    let profiles = support.appendingPathComponent("Widgetify/DisplayProfiles/layouts-v1.json")
    let frame = CGDisplayBounds(display)
    let id = nativeDisplayID(display)
    do {
        let store = try JSONDecoder().decode(DisplayLayoutProfiles.self, from: Data(contentsOf: profiles))
        guard store.version == 1, let saved = store.layouts[DisplayLayoutProfiles.key(frame)], !saved.isEmpty else { return }
        let original = try Data(contentsOf: file)
        guard let widgets = try JSONSerialization.jsonObject(with: original) as? [[String: Any]],
              knownSingleDisplayLayout(widgets, profiles: store),
              widgets.allSatisfy({ widget in
                  guard let key = widget["id"] as? String, let position = saved[key] else { return false }
                  return position.count == 4 && position.allSatisfy(\.isFinite)
              }) else { return }
        let restored = try adaptiveDisplayLayout(original, id: id, frame: frame, profiles: store, allowKnownMixed: true)
        if try writeRecoveredLayout(restored, replacing: original, at: file) {
            for (key, preference) in customWidgetPositionKeys {
                if let position = saved[key] {
                    UserDefaults.standard.set(["x": position[0], "y": position[1]], forKey: preference)
                }
            }
        }
    } catch { /* Runtime retries once AppKit reports a stable screen. */ }
}

private let customWidgetPositionKeys = [
    inspirationComponentID: "custom.inspiration.position.v1",
    String(repeating: "e2", count: 16): "custom.media.position"
]

@discardableResult
private func writeRecoveredLayout(_ data: Data, replacing original: Data, at file: URL) throws -> Bool {
    let before = try JSONSerialization.jsonObject(with: original) as? NSArray
    let after = try JSONSerialization.jsonObject(with: data) as? NSArray
    if before == after { return false }
    let directory = file.deletingLastPathComponent().appendingPathComponent("DisplayProfiles", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let backup = directory.appendingPathComponent("before-" + UUID().uuidString + ".json")
    try original.write(to: backup, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
    guard try Data(contentsOf: file) == original else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: file, options: .atomic)
    return true
}

@_cdecl("WidgetifyBootstrapInspiration") public func bootstrapInspiration() {
    guard Bundle.main.object(forInfoDictionaryKey: "WidgetifyInspirationEnabled") as? Bool == true,
          Bundle.main.object(forInfoDictionaryKey: "WidgetifyStylePreview") as? Bool != true else { return }
    if Bundle.main.object(forInfoDictionaryKey: "WidgetifyIntegrationTest") as? Bool != true {
        prepareStartupDisplayLayout()
    }
    bootstrapMediaDownload()
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey: "custom.inspiration.bootstrap.v1") || defaults.bool(forKey: "custom.inspiration.addOnLaunch") else { return }
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let layout = support.appendingPathComponent("Widgetify/autosaved.widgetlist4")
    do {
        let fm = FileManager.default
        let original = fm.fileExists(atPath: layout.path) ? try Data(contentsOf: layout) : nil
        let screenID = nativeDisplayID(CGMainDisplayID())
        let next = try inspirationLayout(original, screenID: screenID, screen: CGDisplayBounds(CGMainDisplayID()))
        let backupDirectory = support.appendingPathComponent("Widgetify/InspirationIntegration", isDirectory: true)
        try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let backup = backupDirectory.appendingPathComponent("layout-before-v1.json")
        if let original, !fm.fileExists(atPath: backup.path) { try original.write(to: backup, options: .atomic); try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path) }
        try next.write(to: layout, options: .atomic)
        defaults.set(true, forKey: "custom.inspiration.bootstrap.v1")
        defaults.set(false, forKey: "custom.inspiration.addOnLaunch")
        defaults.set([], forKey: inspirationComponentID)
        defaults.synchronize()
    } catch {
        // Leave the original layout intact. A menu entry can request a retry at next launch.
        defaults.set(true, forKey: "custom.inspiration.addOnLaunch")
    }
}

// Register the approved compact surface under its own identity. The native
// shortcuts host supplies the existing desktop/background implementation.
func bootstrapMediaDownload() {
    guard Bundle.main.object(forInfoDictionaryKey:"WidgetifyMediaDownloadEnabled") as? Bool == true else { return }
    let defaults = UserDefaults.standard
    guard !defaults.bool(forKey:"custom.media.bootstrap.v1") || defaults.bool(forKey:"custom.media.addOnLaunch") else {return}
    let fm = FileManager.default
    let support = fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
    let file = support.appendingPathComponent("Widgetify/autosaved.widgetlist4")
    do {
        let data = try Data(contentsOf:file)
        guard var widgets = try JSONSerialization.jsonObject(with:data) as? [[String:Any]] else {return}
        let id=String(repeating:"e2",count:16), screenID=nativeDisplayID(CGMainDisplayID()), screen=CGDisplayBounds(CGMainDisplayID())
        if !widgets.contains(where:{$0["id"] as? String == id}) {
            let width:CGFloat=344,height:CGFloat=179.5,safe=screen.insetBy(dx:24,dy:48)
            let occupied=widgets.compactMap { w -> CGRect? in guard w["screenID"] as? String == screenID,let f=w["winFrame"] as? [[Double]],f.count==2,f.allSatisfy({$0.count==2}) else{return nil};return CGRect(x:f[0][0],y:f[0][1],width:f[1][0],height:f[1][1]) }
            var origin=CGPoint(x:safe.minX,y:safe.maxY-height)
            search: for y in stride(from:safe.maxY-height,through:safe.minY,by: -height-20) {for x in stride(from:safe.minX,through:safe.maxX-width,by:width+20) {let r=CGRect(x:x,y:y,width:width,height:height);if !occupied.contains(where:{$0.intersects(r)}) {origin=r.origin;break search}}}
            widgets.append(["id":id,"name":"widget_name_shortcuts","brief":"widget_brief_shortcuts","type":["shortcuts":[:]] as [String:[String:String]],"needPro":false,"size":[["medium":[:]]] as [[String:[String:String]]],"currentSize":["medium":[:]] as [String:[String:String]],"winFrame":[[origin.x,origin.y],[width,height]],"screenFrame":[[screen.minX,screen.minY],[screen.width,screen.height]],"screenID":screenID,"isFixed":false,"isPined":false])
            let backup=support.appendingPathComponent("Widgetify/MediaIntegration",isDirectory:true);try fm.createDirectory(at:backup,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700]);try data.write(to:backup.appendingPathComponent("layout-before-"+UUID().uuidString+".json"),options:.atomic)
            guard try Data(contentsOf:file)==data else{return}
            try JSONSerialization.data(withJSONObject:widgets).write(to:file,options:.atomic)
            defaults.set([],forKey:id)
        }
        defaults.set(true,forKey:"custom.media.bootstrap.v1");defaults.set(false,forKey:"custom.media.addOnLaunch");defaults.synchronize()
    } catch { /* Leave existing layout untouched on failure. */ }
}

// Require a stable display signature for five samples so transient displays
// during login, wake or remote reconnect do not repeatedly rewrite the layout.
private var displayCandidate = ""
private var displaySamples = 0
private var appliedDisplay = ""
private let appliedWindows = NSMapTable<NSString, NSWindow>.strongToWeakObjects()
@_cdecl("WidgetifyRecoverRuntimeDisplay") public func recoverRuntimeDisplay() {
    guard Thread.isMainThread else {return}
    #if DISPLAY_RECOVERY_TEST
    scheduleDisplayRecoveryFixture()
    #endif
    guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first,
          let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
        displayCandidate = ""; displaySamples = 0; return
    }
    let environmentFrame:CGRect
    #if DISPLAY_RECOVERY_TEST
    environmentFrame=adaptiveFixtureFrame ?? screen.frame
    #else
    environmentFrame=screen.frame
    #endif
    let id = nativeDisplayID(number.uint32Value)
    let signature = id + NSStringFromRect(environmentFrame)
    if signature != displayCandidate {displayCandidate=signature;displaySamples=1;return}
    displaySamples = min(displaySamples + 1, 5)
    guard displaySamples >= 5 else{return}
    guard NSEvent.pressedMouseButtons == 0 else{return}
    let fm=FileManager.default
    let support=fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
    let file=support.appendingPathComponent("Widgetify/autosaved.widgetlist4")
    let storeFile=support.appendingPathComponent("Widgetify/DisplayProfiles/layouts-v1.json")
    guard !adaptiveStoreFailed else{return}
    if adaptiveStore == nil {
        if fm.fileExists(atPath:storeFile.path) {
            do {let saved=try JSONDecoder().decode(DisplayLayoutProfiles.self,from:Data(contentsOf:storeFile));guard saved.version==1 else{throw CocoaError(.fileReadCorruptFile)};adaptiveStore=saved;adaptivePreviousKey=saved.lastKey}
            catch {adaptiveStoreFailed=true;return}
        } else {adaptiveStore=DisplayLayoutProfiles()}
    }
    guard let original=try? Data(contentsOf:file),let raw=try? JSONSerialization.jsonObject(with:original) as? [[String:Any]],!raw.isEmpty,
          knownSingleDisplayLayout(raw,profiles:adaptiveStore!) else{return}
    let currentKey = DisplayLayoutProfiles.key(environmentFrame)
    let frame = [[Double(environmentFrame.minX), Double(environmentFrame.minY)], [Double(environmentFrame.width), Double(environmentFrame.height)]]
    let bindingMismatch = raw.contains { $0["screenID"] as? String != id || ($0["screenFrame"] as? [[Double]]) != frame }
    let switching = signature != appliedDisplay
    let restore = switching || bindingMismatch
    let widgets: [[String: Any]]
    if restore {
        do {
            let migrated = try adaptiveDisplayLayout(original, id: id, frame: environmentFrame, profiles: adaptiveStore!, previous: adaptivePreviousKey, allowKnownMixed: true)
            widgets = try JSONSerialization.jsonObject(with: migrated) as? [[String: Any]] ?? []
            // Commit the binding before waiting for windows, since the original
            // application may not construct them on an unrecognised display.
            try writeRecoveredLayout(migrated, replacing: original, at: file)
        } catch { return }
    } else {
        widgets = raw
    }

    var live: [String: [Double]] = [:]
    var managedWindows: [String: NSWindow] = [:]
    for window in NSApp.windows where NSStringFromClass(type(of: window)) == "Widgetify.WidgetWindow" {
        guard let key = nativeWidgetIdentity(window), widgets.contains(where: { $0["id"] as? String == key }) else { continue }
        if let prior = managedWindows[key], prior.isVisible { continue }
        managedWindows[key] = window
    }
    for widget in widgets {
        guard let key = widget["id"] as? String, let window = managedWindows[key],
              let geometry = widget["winFrame"] as? [[Double]], geometry.count == 2,
              geometry.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else { continue }
        let hidden = key == inspirationComponentID && UserDefaults.standard.bool(forKey: "custom.inspiration.hidden")
        let replaced = appliedWindows.object(forKey: key as NSString) !== window
        if restore || replaced {
            let origin = CGPoint(x: geometry[0][0], y: geometry[0][1])
            if let preference = customWidgetPositionKeys[key] {
                UserDefaults.standard.set(["x": origin.x, "y": origin.y], forKey: preference)
            }
            window.setFrameOrigin(origin)
            if !hidden && (restore || !window.isVisible) { window.orderBack(nil) }
            appliedWindows.setObject(window, forKey: key as NSString)
        }
        let bounds = window.frame
        live[key] = [bounds.minX, bounds.minY, bounds.width, bounds.height]
    }
    guard live.count == widgets.count else { return }
    if restore {
        appliedDisplay = signature
        adaptivePreviousKey = currentKey
        liveSamples = 0
        return
    }
    if live != liveCandidate {
        liveCandidate = live
        liveSamples = 1
        return
    }
    liveSamples = min(liveSamples + 1, 3)
    guard liveSamples >= 3 else { return }
    if adaptiveStore!.layouts[currentKey] != live || adaptiveStore!.lastKey != currentKey {
        var next = adaptiveStore!
        next.layouts[currentKey] = live
        next.lastKey = currentKey
        do {
            try fm.createDirectory(at: storeFile.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: storeFile, options: .atomic)
            adaptiveStore = next
        } catch { return }
    }
    // Keep the original app's disk layout aligned with an intentional drag.
    var aligned = widgets
    for index in aligned.indices {
        guard let key = aligned[index]["id"] as? String, let position = live[key] else { continue }
        aligned[index]["winFrame"] = [[position[0], position[1]], [position[2], position[3]]]
    }
    if let bytes = try? JSONSerialization.data(withJSONObject: aligned),
       let current = try? JSONSerialization.jsonObject(with: original) as? NSArray,
       let updated = try? JSONSerialization.jsonObject(with: bytes) as? NSArray,
       current != updated, (try? Data(contentsOf: file)) == original {
        try? bytes.write(to: file, options: .atomic)
    }

}

#if DISPLAY_RECOVERY_TEST
private var adaptiveFixtureFrame:CGRect?
private var fixtureScheduled=false
private var adaptiveFixtureChecks:[String:Bool]=[:]
private func scheduleDisplayRecoveryFixture() {
    guard !fixtureScheduled,let actual=NSScreen.screens.first?.frame else{return};fixtureScheduled=true
    var original:CGPoint?
    var edited:CGPoint?
    func window()->NSWindow? {NSApp.windows.first{nativeWidgetIdentity($0) != nil}}
    let other=CGRect(x:0,y:0,width:actual.width>1920 ? 1920:1280,height:actual.height>1080 ? 1080:720)
    DispatchQueue.main.asyncAfter(deadline:.now()+11) {original=window()?.frame.origin;adaptiveFixtureFrame=other}
    DispatchQueue.main.asyncAfter(deadline:.now()+21) {
        guard let w=window(),let original else{return}
        let expected=adaptiveWidgetOrigin(CGRect(origin:original,size:w.frame.size),from:actual,to:other)
        adaptiveFixtureChecks["newEnvironmentAnchors"] = w.frame.origin==expected
        w.setFrameOrigin(CGPoint(x:100,y:100));edited=w.frame.origin
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+27) {adaptiveFixtureFrame=nil}
    DispatchQueue.main.asyncAfter(deadline:.now()+38) {
        adaptiveFixtureChecks["restoredOriginal"] = window()?.frame.origin==original
        adaptiveFixtureFrame=other
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+49) {
        adaptiveFixtureChecks["restoredEnvironmentEdit"] = window()?.frame.origin==edited
        adaptiveFixtureChecks["passed"] = adaptiveFixtureChecks.count==3 && adaptiveFixtureChecks.values.allSatisfy{$0}
        let fm=FileManager.default
        if let data=try? JSONSerialization.data(withJSONObject:adaptiveFixtureChecks) {try? data.write(to:fm.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("adaptive-display-test.json"),options:.atomic)}
        adaptiveFixtureFrame=nil
    }
}
#endif

// Profiles contain geometry only, never note contents or component settings.
struct DisplayLayoutProfiles: Codable {
    var version = 1
    var lastKey: String?
    var layouts: [String: [String: [Double]]] = [:]
    static func key(_ frame: CGRect) -> String { "single|\(frame.width)|\(frame.height)" }
    static func bounds(_ key: String) -> CGRect? {
        let p=key.split(separator:"|");guard p.count==3,let w=Double(p[1]),let h=Double(p[2]),w>0,h>0 else{return nil}
        return CGRect(x:0,y:0,width:w,height:h)
    }
}
func adaptiveWidgetOrigin(_ frame: CGRect, from old: CGRect, to new: CGRect) -> CGPoint {
    // Preserve the nearer horizontal edge; the middle third stays centred.
    let relative=(frame.midX-old.minX)/old.width
    let x:CGFloat
    if relative < 1.0/3 {x=new.minX+frame.minX-old.minX}
    else if relative > 2.0/3 {x=new.maxX-(old.maxX-frame.maxX)-frame.width}
    else {x=new.midX+(frame.midX-old.midX)-frame.width/2}
    // Desktop columns retain their distance from the top, not the old bottom.
    let y=new.maxY-(old.maxY-frame.maxY)-frame.height
    return CGPoint(x:min(max(x,new.minX),max(new.minX,new.maxX-frame.width)),y:min(max(y,new.minY),max(new.minY,new.maxY-frame.height)))
}
func adaptiveDisplayLayout(_ data: Data, id: String, frame: CGRect, profiles: DisplayLayoutProfiles, previous: String? = nil, allowKnownMixed: Bool = false) throws -> Data {
    guard var widgets=try JSONSerialization.jsonObject(with:data) as? [[String:Any]],frame.width>0,frame.height>0 else {throw CocoaError(.fileReadCorruptFile)}
    guard Set(widgets.compactMap{$0["screenID"] as? String}).count <= 1 || (allowKnownMixed && knownSingleDisplayLayout(widgets,profiles:profiles)) else {throw CocoaError(.fileReadCorruptFile)}
    let target=profiles.layouts[DisplayLayoutProfiles.key(frame)] ?? [:]
    for i in widgets.indices {
        guard let key=widgets[i]["id"] as? String,let f=widgets[i]["winFrame"] as? [[Double]],f.count==2,f.allSatisfy({$0.count==2 && $0.allSatisfy{$0.isFinite}}),f[1][0]>0,f[1][1]>0,
              let old=widgets[i]["screenFrame"] as? [[Double]],old.count==2,old.allSatisfy({$0.count==2 && $0.allSatisfy{$0.isFinite}}),old[1][0]>0,old[1][1]>0 else {throw CocoaError(.fileReadCorruptFile)}
        let size=CGSize(width:f[1][0],height:f[1][1]);var point:CGPoint
        if let stored=target[key],stored.count==4,stored.allSatisfy(\.isFinite) {point=CGPoint(x:stored[0],y:stored[1])}
        else if let previous,let source=profiles.layouts[previous]?[key],source.count==4,let bounds=DisplayLayoutProfiles.bounds(previous) {
            point=adaptiveWidgetOrigin(CGRect(x:source[0],y:source[1],width:size.width,height:size.height),from:bounds,to:frame)
        } else {point=adaptiveWidgetOrigin(CGRect(x:f[0][0],y:f[0][1],width:size.width,height:size.height),from:CGRect(x:old[0][0],y:old[0][1],width:old[1][0],height:old[1][1]),to:frame)}
        point.x=min(max(point.x,frame.minX),max(frame.minX,frame.maxX-size.width));point.y=min(max(point.y,frame.minY),max(frame.minY,frame.maxY-size.height))
        widgets[i]["winFrame"]=[[point.x,point.y],[size.width,size.height]];widgets[i]["screenID"]=id;widgets[i]["screenFrame"]=[[frame.minX,frame.minY],[frame.width,frame.height]]
    }
    return try JSONSerialization.data(withJSONObject:widgets)
}
private var adaptivePreviousKey:String?
private var liveCandidate:[String:[Double]]=[:]
private var liveSamples=0
private var adaptiveStore:DisplayLayoutProfiles?
private var adaptiveStoreFailed=false

// A single real display can temporarily have both old and current native IDs.
// Accept mixed bindings only when every record belongs to a previously saved
// single-screen environment; unknown multi-display layouts remain protected.
func knownSingleDisplayLayout(_ widgets:[[String:Any]],profiles:DisplayLayoutProfiles)->Bool {
    if Set(widgets.compactMap{$0["screenID"] as? String}).count <= 1 {return true}
    return widgets.allSatisfy { w in
        guard let id=w["id"] as? String,let f=w["screenFrame"] as? [[Double]],f.count==2,f.allSatisfy({$0.count==2}),f[1].allSatisfy({$0.isFinite && $0>0}) else{return false}
        let key=DisplayLayoutProfiles.key(CGRect(x:0,y:0,width:f[1][0],height:f[1][1]))
        return profiles.layouts[key]?[id] != nil
    }
}
