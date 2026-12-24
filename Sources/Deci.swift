import SwiftUI
import CoreAudio
import AudioToolbox
import ServiceManagement
import Synchronization

func address(_ key: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    .init(mSelector:key,mScope:scope,mElement:0)
}
func number(_ id:UInt32,_ key:UInt32)->UInt32 {
    var a=address(key), n:UInt32=0, size:UInt32=4
    return AudioObjectGetPropertyData(id,&a,0,nil,&size,&n)==0 ? n : 0
}
func string(_ id:UInt32,_ key:UInt32)->String {
    var a=address(key), s:Unmanaged<CFString>?, size=UInt32(MemoryLayout<CFString>.size)
    guard AudioObjectGetPropertyData(id,&a,0,nil,&size,&s)==0, let s else{return ""}
    return s.takeRetainedValue() as String
}
struct Activity {
    var playing=[String:[UInt32]]()
    // Apps using a microphone and playing sound at the same time, which is what a call looks like.
    var calling=Set<String>()
}
func activity()->Activity {
    var a=address(kAudioHardwarePropertyProcessObjectList), size:UInt32=0
    guard AudioObjectGetPropertyDataSize(1,&a,0,nil,&size)==0,size>0 else{return Activity()}
    var ids=[UInt32](repeating:0,count:Int(size/4))
    guard AudioObjectGetPropertyData(1,&a,0,nil,&size,&ids)==0 else{return Activity()}
    var groups=[String:[UInt32]](),listening=Set<String>()
    for id in ids {
        let plays=number(id,kAudioProcessPropertyIsRunningOutput)>0,listens=number(id,kAudioProcessPropertyIsRunningInput)>0
        guard plays||listens else{continue}
        let pid=Int32(bitPattern:number(id,kAudioProcessPropertyPID))
        guard pid>0,pid != getpid() else{continue}
        let app=NSRunningApplication(processIdentifier:pid)
        var key=app?.bundleIdentifier ?? string(id,kAudioProcessPropertyBundleID)
        if let range=key.range(of:".helper",options:.caseInsensitive){key=String(key[..<range.lowerBound])}
        if key.isEmpty {key=app?.localizedName ?? "Process \(pid)"}
        if plays{groups[key,default:[]].append(id)}
        if listens{listening.insert(key)}
    }
    return Activity(playing:groups,calling:listening.intersection(groups.keys))
}
struct Failure:Error {let message:String}
func check(_ code:OSStatus)throws{if code != 0 {throw Failure(message:"Audio error \(code). Check System Settings → Privacy & Security → Screen & System Audio Recording, then reopen Deci.")}}
final class Gain: @unchecked Sendable {
    let value=Atomic<Float>(1)
    // Used only by the audio thread once the route has started.
    var current:Float=1
    func render(_ input:UnsafePointer<AudioBufferList>,_ output:UnsafeMutablePointer<AudioBufferList>){
        let src=UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating:input))
        let dst=UnsafeMutableAudioBufferListPointer(output)
        guard let last=src.last else{return}
        let target=value.load(ordering:.relaxed),start=current
        let base=src.count-(last.mNumberChannels==1 ? 2:1)
        guard base>=0 else{return}
        var channel=0,longest=0
        for d in dst {
            let stride=Int(d.mNumberChannels)
            guard stride>0 else{continue}
            defer{channel+=stride}
            guard let out=d.mData?.assumingMemoryBound(to:Float.self) else{continue}
            let frames=Int(d.mDataByteSize)/4/stride
            longest=max(longest,frames)
            for c in 0..<stride where c+channel<2 {
                let k=c+channel
                let buffer=src[base+(last.mNumberChannels==1 ? k:0)]
                let width=Int(buffer.mNumberChannels)
                guard width>0,let data=buffer.mData?.assumingMemoryBound(to:Float.self) else{continue}
                var g=start
                for f in 0..<min(frames,Int(buffer.mDataByteSize)/4/width){
                    g+=(target-g)*0.002
                    out[f*stride+c]=data[f*width+k%width]*g
                }
            }
        }
        var g=start
        for _ in 0..<longest{g+=(target-g)*0.002}
        current=abs(target-g)<0.0001 ? target:g
    }
}
final class Route {
    var tap:UInt32=0,device:UInt32=0,proc:AudioDeviceIOProcID?
    let gain=Gain()
    func start(_ ids:[UInt32],_ uid:String,_ volume:Float)throws{
        guard !uid.isEmpty else{throw Failure(message:"Connect a stereo output first.")}
        gain.value.store(volume,ordering:.relaxed);gain.current=volume
        let t=CATapDescription(stereoMixdownOfProcesses:ids)
        t.name="Deci"
        t.isPrivate=true
        t.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(t,&tap))
        let spec:[String:Any]=["name":"Deci","uid":UUID().uuidString,"private":true,"master":uid,"subdevices":[["uid":uid]],"tapautostart":true,"taps":[["uid":t.uuid.uuidString,"drift":true] as [String:Any]]]
        try check(AudioHardwareCreateAggregateDevice(spec as CFDictionary,&device))
        let level=gain
        try check(AudioDeviceCreateIOProcIDWithBlock(&proc,device,nil){ _,input,_,output,_ in level.render(input,output) })
        try check(AudioDeviceStart(device,proc))
    }
    deinit{
        if let proc {AudioDeviceStop(device,proc);AudioDeviceDestroyIOProcID(device,proc)}
        if device != 0 {AudioHardwareDestroyAggregateDevice(device)}
        if tap != 0 {AudioHardwareDestroyProcessTap(tap)}
    }
}
struct Device:Identifiable,Equatable {
    let id:UInt32
    let name:String
    let uid:String
    static func available(_ scope:UInt32)->[Device]{
        var a=address(kAudioHardwarePropertyDevices), size:UInt32=0
        guard AudioObjectGetPropertyDataSize(1,&a,0,nil,&size)==0,size>=4 else{return []}
        var devices=[UInt32](repeating:0,count:Int(size/4))
        guard AudioObjectGetPropertyData(1,&a,0,nil,&size,&devices)==0 else{return []}
        return devices.compactMap{ id -> Device? in
            var streams=address(kAudioDevicePropertyStreams,scope)
            var bytes:UInt32=0
            guard number(id,kAudioDevicePropertyDeviceIsAlive)>0,
                  AudioObjectGetPropertyDataSize(id,&streams,0,nil,&bytes)==0,bytes>=4 else{return nil}
            var canUse=address(kAudioDevicePropertyDeviceCanBeDefaultDevice,scope)
            var flag:UInt32=0,length:UInt32=4
            guard AudioObjectGetPropertyData(id,&canUse,0,nil,&length,&flag)==0,flag != 0 else{return nil}
            let name=string(id,kAudioObjectPropertyName)
            guard !name.isEmpty,name != "Deci" else{return nil}
            return Device(id:id,name:name,uid:string(id,kAudioDevicePropertyDeviceUID))
        }.sorted{$0.name.localizedStandardCompare($1.name) == .orderedAscending}
    }
}
final class Mixer:ObservableObject {
    @Published var groups=[String:[UInt32]](); @Published var levels=[String:Float](); @Published var warning=""
    // Volumes used only until the current call ends.
    @Published var callLevels=[String:Float]()
    @Published var calling=Set<String>()
    var callPrevious=[String:Float](),callSeen=0,callMissed=0
    static let lowered:Float=0.3
    @Published var autoLower=true{didSet{store.set(autoLower,forKey:"autoLower");endCallLevels();applyAll()}}
    @Published var mainVolume:Float?
    @Published var mainMuted=false
    var mainTouched=Date.distantPast
    @Published var opensAtLogin=SMAppService.mainApp.status == .enabled
    var routes=[String:Route](),previous=[String:Float](),uid="",timer:Timer?
    let store:UserDefaults
    var saved=[String:Float]()
    init(store:UserDefaults = .standard){
        self.store=store
        if store == .standard,let old=UserDefaults(suiteName:"local.parea.SoundBubble"){Self.importSettings(from:old,to:store)}
        _autoLower=Published(initialValue:store.object(forKey:"autoLower") as? Bool ?? true)
        saved=load("levels");levels=saved;previous=load("previous")
        refresh();timer=Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] _ in self?.refresh()}
    }
    // The app used to be called SoundBubble. Bring its settings over once.
    static func importSettings(from old:UserDefaults,to new:UserDefaults){
        guard !new.bool(forKey:"imported") else{return}
        for key in ["levels","previous","autoLower"] where new.object(forKey:key)==nil{
            if let value=old.object(forKey:key){new.set(value,forKey:key)}
        }
        new.set(true,forKey:"imported")
    }
    func load(_ name:String)->[String:Float]{
        (store.dictionary(forKey:name) ?? [:]).compactMapValues{
            guard let v=($0 as? NSNumber)?.floatValue,v.isFinite else{return nil}
            return min(1,max(0,v))
        }
    }
    func save(_ key:String,_ v:Float){
        // Keys made from a process ID mean nothing after that process exits.
        guard !key.hasPrefix("Process ") else{return}
        saved[key]=v==1 ? nil:v
        store.set(saved,forKey:"levels")
        store.set(previous.filter{saved[$0.key] != nil},forKey:"previous")
    }
    @Published var microphones=[Device]()
    @Published var speakers=[Device]()
    @Published var outputID:UInt32=0
    @Published var input:UInt32=0
    @Published var deviceError=""
    func updateDevices(){
        let inputs=Device.available(kAudioDevicePropertyScopeInput)
        if inputs != microphones{microphones=inputs}
        let outputs=Device.available(kAudioDevicePropertyScopeOutput)
        if outputs != speakers{speakers=outputs}
        let mic=number(1,kAudioHardwarePropertyDefaultInputDevice)
        if mic != input {input=mic}
        let speaker=number(1,kAudioHardwarePropertyDefaultOutputDevice)
        if speaker != outputID {outputID=speaker}
    }
    func select(_ device:Device,output isOutput:Bool){
        updateDevices()
        guard (isOutput ? speakers:microphones).contains(device) else{deviceError="\(device.name) disconnected. Choose another device.";return}
        var a=address(isOutput ? kAudioHardwarePropertyDefaultOutputDevice:kAudioHardwarePropertyDefaultInputDevice),id=device.id
        let code=AudioObjectSetPropertyData(1,&a,0,nil,4,&id)
        deviceError=code==0 ? "" : "Couldn’t switch to \(device.name) (\(code)). Check Sound settings."
        // Rebuilds the app volume routes on the new output.
        refresh()
    }
    func refresh(){
        updateDevices()
        updateMain()
        let login=SMAppService.mainApp.status == .enabled
        if login != opensAtLogin{opensAtLogin=login}
        let dev=number(1,kAudioHardwarePropertyDefaultOutputDevice)
        let next=string(dev,kAudioDevicePropertyDeviceUID)
        let now=activity(),found=now.playing
        for key in Array(routes.keys) where next != uid || groups[key] != found[key]{routes[key]=nil}
        uid=next
        if groups != found{groups=found}
        updateCall(now.calling)
        for key in found.keys where routes[key]==nil && level(key) != 1 {apply(key)}
    }
    // MARK: calls
    func updateCall(_ found:Set<String>){
        // Wait briefly at both ends so a short blip doesn't change every volume.
        var next=calling
        if found.isEmpty{callSeen=0;callMissed+=1;if callMissed>=4{next=[]}}
        else{callMissed=0;callSeen+=1;if callSeen>=2 || !calling.isEmpty{next=found}}
        guard next != calling else{return}
        calling=next
        if next.isEmpty{endCallLevels()}
        applyAll()
    }
    func endCallLevels(){callLevels.removeAll();callPrevious.removeAll()}
    func isLowered(_ key:String)->Bool{autoLower && !calling.isEmpty && !calling.contains(key)}
    // The volume in use right now, which is what the slider shows.
    func level(_ key:String)->Float{
        let normal=levels[key] ?? 1
        return isLowered(key) ? callLevels[key] ?? normal*Self.lowered:normal
    }
    // MARK: app volumes
    func applyAll(){for key in groups.keys{apply(key)}}
    @discardableResult func apply(_ key:String)->Bool{
        let v=level(key)
        if v==1 {routes[key]=nil;return true}
        guard let ids=groups[key] else{return false}
        if let r=routes[key]{r.gain.value.store(v,ordering:.relaxed);return true}
        do{let r=Route();try r.start(ids,uid,v);routes[key]=r;warning="";return true}
        catch{
            // Fall back to full volume. This is not saved, so the remembered volume survives for the next launch.
            if isLowered(key){callLevels[key]=1}else{levels[key]=1}
            warning=(error as? Failure)?.message ?? error.localizedDescription
            return false
        }
    }
    func set(_ key:String,_ value:Float){
        let v=min(1,max(0,value))
        if isLowered(key){callLevels[key]=v;apply(key);return}
        levels[key]=v
        if apply(key){save(key,v)}
    }
    func toggleMute(_ key:String){
        let v=level(key)
        if isLowered(key){
            if v>0{callPrevious[key]=v}
            let normal=levels[key] ?? 1
            set(key,v>0 ? 0:callPrevious[key] ?? (normal>0 ? normal:1)*Self.lowered)
        }else{
            if v>0{previous[key]=v}
            set(key,v>0 ? 0:previous[key] ?? 1)
        }
    }
    func reset(){
        routes.removeAll();levels.removeAll();previous.removeAll();saved.removeAll();endCallLevels();warning=""
        store.removeObject(forKey:"levels");store.removeObject(forKey:"previous")
        applyAll()
    }
    func stop(){timer?.invalidate();routes.removeAll()}
    // MARK: main volume
    func settable(_ a:AudioObjectPropertyAddress)->Bool{
        var a=a,yes=DarwinBoolean(false)
        return AudioObjectHasProperty(outputID,&a) && AudioObjectIsPropertySettable(outputID,&a,&yes)==0 && yes.boolValue
    }
    var volumeAddress:AudioObjectPropertyAddress{address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,kAudioDevicePropertyScopeOutput)}
    var muteAddress:AudioObjectPropertyAddress{address(kAudioDevicePropertyMute,kAudioDevicePropertyScopeOutput)}
    func updateMain(){
        // Don't pull the slider back while it is being dragged.
        guard Date().timeIntervalSince(mainTouched)>1 else{return}
        var a=volumeAddress,v:Float=0,size:UInt32=4
        let volume:Float?=settable(a) && AudioObjectGetPropertyData(outputID,&a,0,nil,&size,&v)==0 ? v:nil
        if volume != mainVolume{mainVolume=volume}
        var b=muteAddress,flag:UInt32=0
        size=4
        let muted=AudioObjectHasProperty(outputID,&b) && AudioObjectGetPropertyData(outputID,&b,0,nil,&size,&flag)==0 && flag != 0
        if muted != mainMuted{mainMuted=muted}
    }
    func setMain(_ v:Float){
        var a=volumeAddress,value=v
        guard AudioObjectSetPropertyData(outputID,&a,0,nil,4,&value)==0 else{return}
        mainTouched=Date();mainVolume=v
        if mainMuted && v>0{setMainMuted(false)}
    }
    func setMainMuted(_ on:Bool){
        var a=muteAddress,flag:UInt32=on ? 1:0
        guard settable(a),AudioObjectSetPropertyData(outputID,&a,0,nil,4,&flag)==0 else{return}
        mainTouched=Date();mainMuted=on
    }
    // MARK: login
    func setOpensAtLogin(_ on:Bool){
        do{
            if on{try SMAppService.mainApp.register()}else{try SMAppService.mainApp.unregister()}
            warning=""
        }catch{warning="Couldn’t change Open at Login. \(error.localizedDescription)"}
        let status=SMAppService.mainApp.status
        if on && status == .requiresApproval{
            warning="Allow Deci in System Settings → General → Login Items."
            SMAppService.openSystemSettingsLoginItems()
        }
        opensAtLogin=status == .enabled
    }
}
struct SectionTitle:View{
    let text:String
    init(_ text:String){self.text=text}
    var body:some View{
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}
struct Devices:View{
    @ObservedObject var m:Mixer
    func row(_ title:String,_ symbol:String,_ devices:[Device],_ current:UInt32,output:Bool)->some View{
        let name=devices.first{$0.id==current}?.name ?? (devices.isEmpty ? "None":"Choose…")
        return HStack{
            Label(title,systemImage:symbol)
            Spacer(minLength:16)
            Menu(name){
                ForEach(devices){device in
                    Toggle(device.name,isOn:Binding(get:{device.id==current},set:{_ in m.select(device,output:output)}))
                }
            }
            // Long device names truncate; short ones hug the trailing edge.
            .menuStyle(.button).buttonStyle(.borderless).fixedSize(horizontal:name.count<26,vertical:true)
            .disabled(devices.isEmpty).help("Change the Mac’s \(title.lowercased()) device").accessibilityLabel("\(title) device")
        }
    }
    var body:some View{
        VStack(alignment:.leading,spacing:8){
            SectionTitle("Devices")
            row("Output","speaker.wave.2",m.speakers,m.outputID,output:true)
            row("Input","mic",m.microphones,m.input,output:false)
            if !m.deviceError.isEmpty{Text(m.deviceError).font(.caption).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)}
        }.labelStyle(DeviceLabel())
    }
}
struct DeviceLabel:LabelStyle{
    func makeBody(configuration:Configuration)->some View{
        HStack(spacing:8){configuration.icon.foregroundStyle(.secondary).frame(width:18);configuration.title}
    }
}
struct VolumeSlider:View{
    let name:String
    let value:Float
    let muted:Bool
    let toggle:()->Void
    let change:(Float)->Void
    var body:some View{
        HStack(spacing:6){
            Button(action:toggle){
                Image(systemName:muted ? "speaker.slash.fill":"speaker.fill").foregroundStyle(.secondary).frame(width:16,height:16).contentShape(Rectangle())
            }.buttonStyle(.plain).help(muted ? "Unmute":"Mute").accessibilityLabel(muted ? "Unmute \(name)":"Mute \(name)")
            Slider(value:Binding(get:{value},set:{change(($0*100).rounded()/100)}),in:0...1).controlSize(.small).accessibilityLabel("\(name) volume")
        }
    }
}
struct MainVolume:View{
    @ObservedObject var m:Mixer
    var body:some View{
        VStack(alignment:.leading,spacing:4){
            HStack{
                SectionTitle("Volume")
                Spacer()
                Text(m.mainVolume.map{m.mainMuted ? "Muted":"\(Int(($0*100).rounded()))%"} ?? "Set on device").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            VolumeSlider(name:"Mac",value:m.mainMuted ? 0:m.mainVolume ?? 1,muted:m.mainMuted,toggle:{m.setMainMuted(!m.mainMuted)},change:m.setMain).disabled(m.mainVolume==nil)
        }
    }
}
struct AppRow:View{
    @ObservedObject var m:Mixer
    let key:String
    var body:some View{
        let v=m.level(key)
        let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:key)
        let name=url?.deletingPathExtension().lastPathComponent ?? key
        HStack(spacing:10){
            Group{
                if let url{Image(nsImage:NSWorkspace.shared.icon(forFile:url.path)).resizable()}
                else{Image(systemName:"app.dashed").resizable().foregroundStyle(.secondary).padding(4)}
            }.frame(width:32,height:32).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2){
                HStack{
                    Text(name).lineLimit(1)
                    Spacer()
                    Text(v==0 ? "Muted":"\(Int((v*100).rounded()))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
                VolumeSlider(name:name,value:v,muted:v==0,toggle:{m.toggleMute(key)},change:{m.set(key,$0)})
            }
        }
    }
}
struct Panel:View {
    @ObservedObject var m:Mixer
    var rows:some View{
        VStack(spacing:12){ForEach(m.groups.keys.sorted(),id:\.self){AppRow(m:m,key:$0)}}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            HStack{
                Text("Deci").font(.headline)
                Spacer()
                Menu{
                    Section("Settings"){
                        Toggle("Open at Login",isOn:Binding(get:{m.opensAtLogin},set:{m.setOpensAtLogin($0)}))
                        Toggle("Lower Apps During Calls",isOn:$m.autoLower)
                    }
                    Divider()
                    Button("Reset All Volumes"){m.reset()}.disabled(m.levels.isEmpty)
                    Divider()
                    Button("Quit Deci"){m.stop();NSApp.terminate(nil)}
                }label:{Image(systemName:"ellipsis.circle")}
                .menuStyle(.button).buttonStyle(.borderless).menuIndicator(.hidden).fixedSize().help("More").accessibilityLabel("More")
            }
            Divider()
            MainVolume(m:m)
            Divider()
            Devices(m:m)
            Divider()
            HStack{
                SectionTitle("Apps")
                Spacer()
                if m.autoLower && !m.calling.isEmpty{
                    Label("Lowered for call",systemImage:"phone.fill").font(.caption).foregroundStyle(.secondary).help("Changes you make now last until the call ends")
                }
            }
            if m.groups.isEmpty{
                Text("Apps appear here while they play audio.").foregroundStyle(.secondary).frame(maxWidth:.infinity).padding(.vertical,10)
            }else if m.groups.count>6{
                ScrollView{rows.padding(.trailing,10)}.frame(height:300)
            }else{rows}
            if !m.warning.isEmpty{Text(m.warning).font(.caption).foregroundStyle(.red).fixedSize(horizontal:false,vertical:true)}
        }.padding(14).frame(width:310)
        .onAppear{m.refresh()}
    }
}
@main struct Deci:App {
    @StateObject var mixer=Mixer()
    var body:some Scene{MenuBarExtra("Deci",systemImage:"waveform.circle"){Panel(m:mixer)}.menuBarExtraStyle(.window)}
}
