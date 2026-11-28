import AppKit
@main struct InspirationIntegrationTests {
    static func main() throws {
        let screen=NSRect(x: 0, y: 0, width: 1920, height: 1080)
        let old:[[String:Any]]=[["id":"existing", "screenID":"test", "winFrame":[[24,673],[344,359]], "untouched":["path":"/original/folder", "value":42]]]
        let original=try JSONSerialization.data(withJSONObject:old)
        let next=try inspirationLayout(original,screenID:"test",screen:screen)
        let widgets=try JSONSerialization.jsonObject(with:next) as! [[String:Any]]
        precondition(widgets.count==2 && NSDictionary(dictionary:widgets[0]).isEqual(to:old[0]))
        let added=widgets[1]
        precondition(added["id"] as? String==inspirationComponentID && added["name"] as? String=="widget_name_shortcuts")
        let frame=added["winFrame"] as! [[Double]]
        precondition(!NSRect(x:frame[0][0],y:frame[0][1],width:frame[1][0],height:frame[1][1]).intersects(NSRect(x:24,y:673,width:344,height:359)))
        let again=try inspirationLayout(next,screenID:"test",screen:screen)
        let againValues = try JSONSerialization.jsonObject(with:again) as! NSArray
        precondition(againValues.isEqual(to:widgets))
        do { _=try inspirationLayout(Data("invalid".utf8),screenID:"test",screen:screen);preconditionFailure("Corrupt layout must be rejected") } catch {}
        let saved: [[String: Any]] = [["id": "retained", "screenID": "old", "screenFrame": [[0,0],[1920,1080]], "winFrame": [[1560,690],[344,179.5]], "settings": ["keep": true]]]
        let savedData = try JSONSerialization.data(withJSONObject: saved)
        let recovered = try recoveredScreenLayout(savedData, screens: [("new", screen)])!
        var expected = saved; expected[0]["screenID"] = "new"
        let recoveredValues = try JSONSerialization.jsonObject(with: recovered) as! NSArray
        precondition(recoveredValues.isEqual(to: expected))
        let unchanged = try recoveredScreenLayout(recovered, screens: [("new", screen)])
        precondition(unchanged == nil)
        let missing = try recoveredScreenLayout(savedData, screens: [])
        let multiple = try recoveredScreenLayout(savedData, screens: [("new",screen),("other",screen)])
        precondition(missing == nil && multiple == nil)
        var mixed = saved; var second = saved[0]; second["screenID"] = "other"; mixed.append(second)
        let mixedData = try JSONSerialization.data(withJSONObject: mixed)
        let disconnected = try recoveredScreenLayout(mixedData, screens: [("new",screen)])
        precondition(disconnected == nil)
        let smaller = try recoveredScreenLayout(savedData, screens: [("new", CGRect(x:0,y:0,width:1280,height:720))])!
        let sameIDResize = try recoveredScreenLayout(savedData,screens:[("old",CGRect(x:0,y:0,width:1280,height:720))])!
        let sameValues = try JSONSerialization.jsonObject(with:sameIDResize) as! [[String:Any]]
        precondition((sameValues[0]["winFrame"] as! [[Double]])[0] == [936,540.5])
        let resizeAgain = try recoveredScreenLayout(sameIDResize,screens:[("old",CGRect(x:0,y:0,width:1280,height:720))])
        precondition(resizeAgain == nil)
        let smallerWidgets = try JSONSerialization.jsonObject(with: smaller) as! [[String:Any]]
        let smallerFrame = smallerWidgets[0]["winFrame"] as! [[Double]]
        precondition(smallerFrame[0][0] == 936 && smallerFrame[0][1] == 540.5)
        do { _ = try recoveredScreenLayout(Data("invalid".utf8), screens: [("new",screen)]); preconditionFailure() } catch {}
        let large=CGRect(x:0,y:0,width:2560,height:1440)
        let oldWindow=CGRect(x:1560,y:869.5,width:344,height:179.5)
        precondition(adaptiveWidgetOrigin(oldWindow,from:screen,to:large)==CGPoint(x:2200,y:1229.5))
        precondition(adaptiveWidgetOrigin(CGRect(x:16,y:869.5,width:344,height:179.5),from:screen,to:large)==CGPoint(x:16,y:1229.5))
        precondition(adaptiveWidgetOrigin(CGRect(x:736,y:869.5,width:344,height:179.5),from:screen,to:large)==CGPoint(x:1056,y:1229.5))
        var profiles=DisplayLayoutProfiles();let keyA=DisplayLayoutProfiles.key(screen),keyB=DisplayLayoutProfiles.key(large)
        profiles.layouts[keyA]=["retained":[1560,690,344,179.5]];profiles.lastKey=keyA
        let toB=try adaptiveDisplayLayout(savedData,id:"remote-changing-id",frame:large,profiles:profiles,previous:keyA)
        let bValues=try JSONSerialization.jsonObject(with:toB) as! [[String:Any]]
        precondition((bValues[0]["winFrame"] as! [[Double]])[0] == [2200,1050])
        profiles.layouts[keyB]=["retained":[2100,900,344,179.5]]
        let restoredB=try adaptiveDisplayLayout(toB,id:"another-remote-id",frame:large,profiles:profiles,previous:keyA)
        let restoredValues=try JSONSerialization.jsonObject(with:restoredB) as! [[String:Any]]
        precondition((restoredValues[0]["winFrame"] as! [[Double]])[0] == [2100,900])
        let backA=try adaptiveDisplayLayout(restoredB,id:"local-new-id",frame:screen,profiles:profiles,previous:keyB)
        let aValues=try JSONSerialization.jsonObject(with:backA) as! [[String:Any]]
        precondition((aValues[0]["winFrame"] as! [[Double]])[0] == [1560,690])
        precondition(NSDictionary(dictionary:aValues[0]["settings"] as! [String:Any]).isEqual(to:["keep":true]))
        let persisted=try JSONDecoder().decode(DisplayLayoutProfiles.self,from:JSONEncoder().encode(profiles))
        precondition(persisted.layouts==profiles.layouts && persisted.lastKey==keyA)
        do {_=try adaptiveDisplayLayout(mixedData,id:"new",frame:large,profiles:profiles);preconditionFailure()} catch {}
        var partial = bValues
        var extra = partial[0];extra["id"]="other-widget";extra["screenID"]="1000-2-1";extra["screenFrame"]=[[0.0,0.0],[1920.0,1080.0]]
        partial.append(extra)
        profiles.layouts[keyA]?["other-widget"]=[16,500,164,180]
        precondition(knownSingleDisplayLayout(partial,profiles:profiles))
        let partialData=try JSONSerialization.data(withJSONObject:partial)
        let fixedPartial=try adaptiveDisplayLayout(partialData,id:"1000-2-1",frame:screen,profiles:profiles,allowKnownMixed:true)
        let fixedValues=try JSONSerialization.jsonObject(with:fixedPartial) as! [[String:Any]]
        precondition(fixedValues.count==2 && fixedValues.allSatisfy{$0["screenID"] as? String == "1000-2-1"})
        partial[1]["screenFrame"]=[[0.0,0.0],[9999.0,9999.0]]
        precondition(!knownSingleDisplayLayout(partial,profiles:profiles))
        print("PASS: partial native-ID transition recovers known single-screen profiles; unknown multi-screen metadata stays protected")
        print("PASS: edge/centre anchoring, new resolution adaptation, per-environment edits, A-B-A restoration, changing virtual IDs, restart persistence, metadata and ambiguous-monitor protection")
        print("PASS: screen recovery preserves metadata, is idempotent, clamps resized displays and skips ambiguous/disconnected displays")
        let fresh=try inspirationLayout(nil,screenID:"test",screen:screen)
        let freshValues = try JSONSerialization.jsonObject(with:fresh) as! NSArray
        precondition(freshValues.count==1)
        if CommandLine.arguments.count > 1 {
            let path = URL(fileURLWithPath: CommandLine.arguments[1])
            let bytes = try Data(contentsOf:path)
            let originals = try JSONSerialization.jsonObject(with:bytes) as! [[String:Any]]
            let result = try inspirationLayout(bytes,screenID:"test",screen:screen)
            let merged = try JSONSerialization.jsonObject(with:result) as! [[String:Any]]
            precondition(merged.count == originals.count+1)
            for (a,b) in zip(originals,merged) { precondition(NSDictionary(dictionary:a).isEqual(to:b)) }
            let after = try Data(contentsOf:path)
            precondition(after == bytes)
            print("PASS: read-only real layout check preserves all \(originals.count) original widgets")
        }
        print("PASS: integration preserves original widget metadata, avoids overlap, adds once, supports fresh layouts and rejects corrupt layouts")
    }
}
