-- Ceciplayer generated v1 4f62e69b111c874ed8d747d78ae2449bdb2816b9f0c09ae1b598149c919c5356
local base = "https://raw.githubusercontent.com/Surfinactant/ceciplayer/main/"
local function playMovie(...)
-- CC:Tweaked colour video player. Run with a raw manifest URL.
local manifestURL, controls = ...
if type(controls) ~= "table" then controls = nil end
local paused, lost = nil, 0
local function now()
    return (paused or os.epoch("utc")) - lost
end
local function waitUntil(deadline)
    repeat
        sleep(math.max(0, (deadline - now()) / 1000))
        while paused do os.pullEvent("ceciplayer_resume") end
    until now() >= deadline
end
local baseURL = type(manifestURL) == "string"
    and manifestURL:match("^(https://.+/)manifest%.json$")

if not baseURL then
    error("Usage: player <HTTPS manifest.json URL>", 0)
end

local function download(url, timeout)
    if not http or not http.get then
        error("This server has disabled the CC HTTP API.", 0)
    end
    local response, reason, failed
    if timeout then
        response, reason, failed = http.get { url = url, binary = true, timeout = timeout }
    else
        response, reason, failed = http.get(url, nil, true)
    end
    if not response then
        if failed then failed.close() end
        error("Cannot download " .. url .. ": " .. tostring(reason), 0)
    end
    local ok, body = pcall(response.readAll)
    response.close()
    if not ok then error(body, 0) end
    if not body then error("Empty response from " .. url, 0) end
    return body
end

local function integer(value, minimum, maximum)
    return type(value) == "number" and value >= minimum
        and value <= maximum and value % 1 == 0
end

local manifest = textutils.unserialiseJSON(download(manifestURL))
if type(manifest) ~= "table" or manifest.version ~= 1
    or not integer(manifest.columns, 2, 164)
    or not integer(manifest.rows, 2, 81)
    or (manifest.fps ~= 5 and manifest.fps ~= 10 and manifest.fps ~= 20)
    or (manifest.palette ~= "standard" and manifest.palette ~= "adaptive")
    or type(manifest.chunks) ~= "table" or #manifest.chunks == 0 then
    error("Invalid or unsupported video manifest.", 0)
end
for _, chunk in ipairs(manifest.chunks) do
    if type(chunk) ~= "table" or type(chunk.file) ~= "string"
        or not chunk.file:match("^frames/%d+%.bin$")
        or not integer(chunk.frames, 1, manifest.fps * 5) then
        error("Invalid frame chunk in manifest.", 0)
    end
end

local monitor = peripheral.find("monitor", function(_, device)
    return device.isColor()
end)
if not monitor then error("Connect an Advanced Monitor to this computer.", 0) end

local columns, rows = manifest.columns, manifest.rows
local adaptive = manifest.palette == "adaptive"
local headerSize = adaptive and 48 or 0
local oldScale = monitor.getTextScale()
local oldForeground, oldBackground = monitor.getTextColor(), monitor.getBackgroundColor()
local oldPalette = {}
for index = 0, 15 do
    oldPalette[index] = { monitor.getPaletteColor(2 ^ index) }
end
local standard = {
    0xf0f0f0, 0xf2b233, 0xe57fd8, 0x99b2f2, 0xdede6c, 0x7fcc19, 0xf2b2cc, 0x4c4c4c,
    0x999999, 0x4c99b2, 0xb266e5, 0x3366cc, 0x7f664c, 0x57a64e, 0xcc4c4c, 0x111111,
}

local glyphs, foregrounds, backgrounds = {}, {}, {}
for index = 0, 31 do glyphs[index] = string.char(128 + index) end
for index = 0, 255 do
    foregrounds[index] = ("%x"):format(math.floor(index / 16))
    backgrounds[index] = ("%x"):format(index % 16)
end

local function fetch(index)
    local chunk = manifest.chunks[index]
    local bytes = download(baseURL .. chunk.file)
    if #bytes ~= headerSize + columns * rows * 2 * chunk.frames then
        error("Invalid size for " .. chunk.file, 0)
    end
    return bytes
end

local activeSpeaker
local function prepareAudio()
    local chunks = type(manifest.audio) == "table" and manifest.audio.dfpwm
    if type(chunks) ~= "table" or #chunks == 0 then return end
    local speaker = peripheral.find("speaker", function(_, device)
        return type(device.playAudio) == "function"
    end)
    if not speaker then
        print("No speaker with playAudio. Playing video only.")
        return
    end
    local speakerName = peripheral.getName(speaker)
    local decode = require("cc.audio.dfpwm").make_decoder()

    local function samplesFor(chunk)
        if type(chunk) ~= "table" or type(chunk.file) ~= "string"
            or not chunk.file:match("^audio/%d+%.dfpwm$")
            or not integer(chunk.bytes, 1, 15000) then
            error("Invalid audio chunk in manifest.", 0)
        end
        local bytes = download(baseURL .. chunk.file, 5)
        if #bytes ~= chunk.bytes then error("Invalid size for " .. chunk.file, 0) end
        return decode(bytes)
    end

    local first = samplesFor(chunks[1])
    return function()
        if not speaker.playAudio(first) then
            error("Speaker rejected the first audio buffer.", 0)
        end
        first = nil
        activeSpeaker = speaker
        for index = 2, #chunks do
            local samples = samplesFor(chunks[index])
            if not speaker.playAudio(samples) then
                local timeout = os.startTimer(5)
                while true do
                    local event, id = os.pullEvent()
                    if event == "speaker_audio_empty" and id == speakerName
                        and speaker.playAudio(samples) then
                        os.cancelTimer(timeout)
                        break
                    end
                    if (event == "timer" and id == timeout)
                        or (event == "peripheral_detach" and id == speakerName) then
                        os.cancelTimer(timeout)
                        error("Speaker stopped accepting audio.", 0)
                    end
                end
            end
        end
    end
end

local function audioFailure(reason)
    if reason == "Terminated" then error(reason, 0) end
    print("Audio unavailable. Playing video only.")
    print(tostring(reason))
end

local function prepareNoteblock()
    if manifest.audio.noteblock ~= "notes.json" then error("Invalid noteblock filename.", 0) end
    local speaker = (controls and controls.cinema) or peripheral.find("speaker", function(_, device)
        return type(device.playNote) == "function"
    end)
    if not speaker then
        print("No speaker with playNote. Playing video only.")
        return
    end
    local score = textutils.unserialiseJSON(download(baseURL .. "notes.json", 5))
    if type(score) ~= "table" or (score.version ~= 1 and score.version ~= 2)
        or type(score.notes) ~= "table" then
        error("Invalid noteblock score.", 0)
    end
    local totalTicks = 0
    for _, chunk in ipairs(manifest.chunks) do
        totalTicks = totalTicks + chunk.frames * (20 / manifest.fps)
    end
    local allowed = {bass=true, guitar=true, harp=true, flute=true, bell=true,
                     basedrum=true, snare=true, hat=true}
    local previousTick, simultaneous = -1, 0
    local legacy = score.version == 1
    local notes = legacy and {} or score.notes
    for i, note in ipairs(score.notes) do
        if type(note) ~= "table" or not integer(note[1], math.max(0, previousTick), totalTicks - 1) then
            error("Invalid noteblock note.", 0)
        end
        simultaneous = note[1] == previousTick and simultaneous + 1 or 1
        local instrument, pitch, volume = "harp", note[2], 0.8
        if not legacy then instrument, pitch, volume = note[2], note[3], note[4] end
        if simultaneous > (legacy and 1 or 6) or not allowed[instrument]
            or not integer(pitch, 0, 24)
            or type(volume) ~= "number" or not (volume > 0 and volume <= 1) then
            error("Invalid noteblock note.", 0)
        end
        if legacy then notes[i] = {note[1], instrument, pitch, volume} end
        previousTick = note[1]
    end
    local index = 1
    local enabled, warned = true, false
    return function(firstTick, endTick, startTime)
        if not enabled then return end
        local note = notes[index]
        while note and note[1] < endTick do
            local target = (note[1] - firstTick) * 50 + startTime
            if paused or target > now() then waitUntil(target) end
            local ok, played = pcall(speaker.playNote, note[2], note[4], note[3])
            if not ok or (legacy and not played) then
                enabled = false
                audioFailure(ok and "Speaker rejected a note." or played)
                return
            elseif not played and not warned then
                print("Speaker rejected a note. Skipping rejected notes.")
                warned = true
            end
            index = index + 1
            note = notes[index]
        end
    end
end

local function fitMonitor()
    for halfSteps = 10, 1, -1 do
        monitor.setTextScale(halfSteps / 2)
        local width, height = monitor.getSize()
        if width >= columns and height >= rows then return end
    end
    local width, height = monitor.getSize()
    error(("Monitor is %dx%d at maximum resolution. Video needs %dx%d cells.")
        :format(width, height, columns, rows), 0)
end

local previousRows, characters, foreground, background = {}, {}, {}, {}
local function renderChunk(bytes, frames, startTime)
    if adaptive then
        for index = 0, 15 do
            local red, green, blue = bytes:byte(index * 3 + 1, index * 3 + 3)
            monitor.setPaletteColor(2 ^ index, red * 65536 + green * 256 + blue)
        end
    end
    local offset = headerSize + 1
    local rowBytes = columns * 2
    local frameTime = 1 / manifest.fps
    local deadline = startTime
    for _ = 1, frames do
        for row = 1, rows do
            local packed = bytes:sub(offset, offset + rowBytes - 1)
            offset = offset + rowBytes
            if packed ~= previousRows[row] then
                previousRows[row] = packed
                for column = 1, columns do
                    local glyph, colour = packed:byte(2 * column - 1, 2 * column)
                    characters[column] = glyphs[glyph]
                    if not characters[column] then error("Invalid video glyph.", 0) end
                    foreground[column] = foregrounds[colour]
                    background[column] = backgrounds[colour]
                end
                monitor.setCursorPos(1, row)
                monitor.blit(table.concat(characters), table.concat(foreground),
                    table.concat(background))
            end
        end
        deadline = deadline + frameTime * 1000
        waitUntil(deadline)
    end
end

local function playVideo(current, notes)
    local firstTick = 0
    for index, chunk in ipairs(manifest.chunks) do
        local endTick = firstTick + chunk.frames * (20 / manifest.fps)
        local following
        while paused do os.pullEvent("ceciplayer_resume") end
        local startTime = now()
        local tasks = {function() renderChunk(current, chunk.frames, startTime) end}
        if notes then
            tasks[#tasks + 1] = function() notes(firstTick, endTick, startTime) end
        end
        if index < #manifest.chunks then
            tasks[#tasks + 1] = function() following = fetch(index + 1) end
        end
        if #tasks > 1 then
            parallel.waitForAll(table.unpack(tasks))
        else
            tasks[1]()
        end
        current, firstTick = following, endTick
    end
end

local monitorChanged = false
local function play()
    local current = fetch(1)
    monitorChanged = true
    fitMonitor()
    monitor.setBackgroundColor(colors.black)
    monitor.clear()
    if not adaptive then
        for index, rgb in ipairs(standard) do
            monitor.setPaletteColor(2 ^ (index - 1), rgb)
        end
    end

    local noteblock = type(manifest.audio) == "table" and manifest.audio.noteblock ~= nil
    local available, stream = pcall(noteblock and prepareNoteblock or prepareAudio)
    if not available then
        audioFailure(stream)
        stream = nil
    end
    if noteblock then
        playVideo(current, stream)
    elseif stream then
        parallel.waitForAll(
            function()
                local played, problem = pcall(stream)
                if not played then audioFailure(problem) end
            end,
            function() playVideo(current) end
        )
    else
        playVideo(current)
    end
end

local action
local function listen()
    local name = peripheral.getName(monitor)
    while true do
        local event, key, held = os.pullEvent()
        local touch = event == "monitor_touch" and key == name
        if event == "key" and not held and (key == keys.q or key == keys.n) then
            action = key == keys.q and "stop" or "next"
            return
        elseif touch or (event == "key" and not held and key == keys.space) then
            if manifest.audio and manifest.audio.dfpwm then
                print("No pause for DFPWM.")
            elseif paused then
                lost = lost + os.epoch("utc") - paused
                paused = nil
                os.queueEvent("ceciplayer_resume")
                print("Playing")
            else
                paused = os.epoch("utc")
                print("Paused")
            end
        end
    end
end
local function run()
    if controls then parallel.waitForAny(play, listen) else play() end
end
local ready, problem = pcall(run)
local function restoreMonitor()
    monitor.setTextScale(oldScale)
    for index = 0, 15 do
        monitor.setPaletteColor(2 ^ index, table.unpack(oldPalette[index]))
    end
    monitor.setTextColor(oldForeground)
    monitor.setBackgroundColor(oldBackground)
    monitor.clear()
end
if monitorChanged then
    local restored, restoreError = pcall(restoreMonitor)
    if ready and not restored then error(restoreError, 0) end
end
if not ready or action then
    if activeSpeaker and activeSpeaker.stop then pcall(activeSpeaker.stop) end
    if not ready then error(problem, 0) end
end
return action

end
-- Cinema Link 1 discovery and Cinema Sound 3 over Rednet.
local link, sound, remote = "cinema.link.1", "cinema.notes.3", "ceciplayer.remote.1"
local names = {"SCREEN","FRONT-L","FRONT-R","SIDE-L","SIDE-R"}
local marks = {"FL","FR","SL","SR"}
local allowed = {harp=true,bass=true,guitar=true,flute=true,bell=true,basedrum=true,snare=true,hat=true}
local function modem()
    local m = peripheral.find("modem",function(_,v) return v.isWireless() end)
    assert(m,"Attach a wireless modem to this computer.")
    rednet.open(peripheral.getName(m))
end
local function monitorHere()
    return peripheral.find("monitor",function(_,m) return m.isColor() end)
end
local function readFile(path)
    if not fs.exists(path) or fs.isDir(path) then return end
    local f=assert(fs.open(path,"r"))
    local data=f.readAll()
    f.close()
    return data
end
local function number(n)
    return type(n)=="number" and n>=0 and n%1==0
end
local function scan()
    modem()
    local token=os.epoch("utc")
    local seen,ids={},{}
    rednet.broadcast({scan=token},link)
    local stop=os.clock()+3
    while os.clock()<stop do
        local peer,b=rednet.receive(link,math.max(0,stop-os.clock()))
        if type(b)=="table" and b.scanId==token and names[b.slot] then
            local name=names[b.slot]
            if seen[name] and seen[name]~=peer then error("DUPLICATE "..name,0) end
            seen[name]=peer
            if b.ok then ids[name]=peer end
        end
    end
    local count=0
    for _,name in ipairs(names) do
        if ids[name] then count=count+1 end
        print(name.."  "..(ids[name] and "OK #"..ids[name] or seen[name] and "CHECK DEVICE" or "OFFLINE"))
    end
    print(count.."/5")
    if ids.SCREEN then
        local f=assert(fs.open("/ceciplayer.cfg","w"))
        f.write(textutils.serialize(ids))
        f.close()
        print("Saved /ceciplayer.cfg")
    end
    return ids
end
local function readIDs()
    for _,p in ipairs({"/ceciplayer.cfg","/cinema.cfg"}) do
        local data=readFile(p)
        local ids=data and textutils.unserialize(data)
        if type(ids)=="table" and number(ids.SCREEN) then return ids end
    end
end
local function quit(e,k)
    return (e=="key" and k==keys.x) or ((e=="char" or e=="paste") and (k=="x" or k=="X"))
end
local function respond(id,packet,slot,device)
    if type(packet.scan)=="number" then
        rednet.send(id,{scanId=packet.scan,slot=slot,ok=device~=nil},link)
    end
end
local function speakerNode(slot,screen)
    local function device() return peripheral.find("speaker") end
    local timer,ok
    local function ack()
        if not device() then ok=false end
        rednet.send(screen,{slot=slot,ok=ok},sound)
    end
    local function note(i,v,n)
        local s=device()
        if not s then ok=false return end
        local good,played=pcall(s.playNote,i,v,n)
        if (not good or not played) and s.playSound then
            good,played=pcall(s.playSound,"minecraft:block.note_block."..i,v,2^((n-12)/12))
        end
        ok=good and played==true
    end
    print(names[slot].." #"..os.getComputerID().." / SCREEN #"..screen)
    print(device() and "READY / X: exit" or "CHECK SPEAKER / X: exit")
    ack()
    while true do
        local e,id,b,p=os.pullEvent()
        if quit(e,id) then return end
        if e=="rednet_message" and type(b)=="table" then
            if p==link then respond(id,b,slot,device())
            elseif p==sound and id==screen then
                if b.test then
                    if timer then os.cancelTimer(timer) end
                    timer=os.startTimer(0.1+(slot-2)*0.65)
                elseif b.probe then ack()
                elseif allowed[b.i] and type(b.v)=="number" and b.v>0 and b.v<=1
                    and number(b.n) and b.n<=24 then note(b.i,b.v,b.n) end
            end
        elseif e=="timer" and id==timer then
            timer=nil
            note("bell",1,slot*4)
            ack()
        end
    end
end
local function validMovie(id)
    return type(id)=="string" and #id<=64 and id:match("^[a-z0-9][a-z0-9_-]*$")
end
local function validKey(k)
    return k==keys.q or k==keys.n or k==keys.space or k==keys.up or k==keys.down
        or k==keys.r or k==keys.m or k==keys.enter or k==keys.pageUp or k==keys.pageDown
end
local function measure(m)
    local old=m.getTextScale()
    local ok,w,h=pcall(function() m.setTextScale(0.5) return m.getSize() end)
    m.setTextScale(old)
    if not ok then error(w,0) end
    print(("Scale 0.5: %dx%d cells"):format(w,h))
    print(("Video: %dx%d"):format(2*w,3*h))
end

-- The screen runs the original menu and player. Only terminal rows and
-- whitelisted input events travel between the projection room and screen.
local function session(runMenu,peer,msg)
    local wall=assert(monitorHere(),"SCREEN needs an Advanced Monitor")
    local saved=term.current()
    local panel=window.create(saved,1,1,51,19,false)
    local function send(op,value)
        rednet.send(peer,{session=msg.session,op=op,value=value},remote)
    end
    local stats={}
    local audio={}
    function audio.test()
        stats={}
        rednet.broadcast({test=true},sound)
    end
    function audio.playNote(i,v,n)
        rednet.broadcast({i=i,v=v,n=n},sound)
        return true
    end
    local function frame()
        local rows={}
        for y=1,19 do rows[y]={panel.getLine(y)} end
        local parts={"Audio"}
        for j,label in ipairs(marks) do
            local entry=stats[j+1]
            local mark=entry and os.clock()-entry.time<6 and entry.mark or "-"
            parts[#parts+1]=label..mark
        end
        local text=table.concat(parts," ")
        local row=rows[1][1]:find("CECIPLAYER",1,true) and 2 or 18
        local cut=51-#text
        rows[row]={rows[row][1]:sub(1,cut)..text,rows[row][2]:sub(1,cut)..("0"):rep(#text),
                   rows[row][3]:sub(1,cut)..("f"):rep(#text)}
        send("frame",rows)
    end
    local function loop()
        local co=coroutine.create(function() runMenu(msg.id,wall,audio) end)
        local filter
        local function step(...)
            local kind=(...)
            if filter and filter~=kind and kind~="terminate" then return end
            local ok,f=coroutine.resume(co,...)
            if not ok then error(f,0) end
            filter=f
        end
        local last=os.clock()
        send("ready")
        rednet.broadcast({probe=true},sound)
        local clock=os.startTimer(2)
        step()
        frame()
        while coroutine.status(co)~="dead" do
            local event=table.pack(os.pullEventRaw())
            local e,a,b,p=table.unpack(event,1,event.n)
            if e=="terminate" or quit(e,a) then
                pcall(step,"terminate")
                return "exit"
            elseif e=="timer" and a==clock then
                if os.clock()-last>14 then
                    pcall(step,"terminate")
                    error("Projector timeout",0)
                end
                rednet.broadcast({probe=true},sound)
                frame()
                clock=os.startTimer(2)
            elseif e=="rednet_message" and type(b)=="table" then
                if p==link then respond(a,b,1,monitorHere())
                elseif p==sound and number(b.slot) and b.slot>=2 and b.slot<=5 then
                    stats[b.slot]={time=os.clock(),mark=b.ok==true and "+" or b.ok==false and "!" or "?"}
                elseif p==remote and a==peer and b.session==msg.session then
                    last=os.clock()
                    if b.op=="close" then pcall(step,"terminate") return
                    elseif b.op=="key" and validKey(b.key) then step("key",b.key,false) frame()
                    elseif b.op=="click" and number(b.x) and number(b.y)
                        and b.x>=1 and b.x<=51 and b.y>=1 and b.y<=19 then
                        step("mouse_click",1,b.x,b.y) frame()
                    end
                end
            else
                step(table.unpack(event,1,event.n))
                if e=="key" or e=="monitor_touch" or e=="http_success" and not msg.id then
                    local first=panel.getLine(1)
                    if e~="http_success" or first:find("CECIPLAYER",1,true) then frame() end
                end
            end
        end
        os.cancelTimer(clock)
    end
    term.redirect(panel)
    local ok,result=pcall(loop)
    term.redirect(saved)
    if not ok then send("error",tostring(result)) print(result)
    else send("done") end
    return result=="exit"
end

local function screenNode(owner,runMenu)
    print("SCREEN #"..os.getComputerID().." / PROJECTOR #"..owner)
    while true do
        print(monitorHere() and "READY / X: exit" or "CHECK ADVANCED MONITOR / X: exit")
        while true do
            local e,id,m,p=os.pullEvent()
            if quit(e,id) then return end
            if e=="rednet_message" and type(m)=="table" then
                if p==link then respond(id,m,1,monitorHere())
                elseif p==remote and id~=owner and m.op=="open" and number(m.session) then
                    rednet.send(id,{op="denied",session=m.session},remote)
                elseif p==remote and id==owner and m.op=="open" and number(m.session)
                    and (m.id==nil or validMovie(m.id) or m.id=="--size") then
                    local ok,stop=pcall(session,runMenu,id,m)
                    if not ok then rednet.send(id,{session=m.session,op="error",value=tostring(stop)},remote)
                    elseif stop then return end
                    break
                end
            end
        end
    end
end
local function projector(screen,id,runMenu)
    assert(screen~=os.getComputerID(),"Invalid SCREEN ID. Run ceciplayer --scan")
    local sid=os.epoch("utc")
    local function send(op,k,x,y)
        rednet.send(screen,{session=sid,op=op,id=id,key=k,x=x,y=y},remote)
    end
    local program = shell and fs.getName(shell.getRunningProgram()) or "ceciplayer"
    local help = "On #"..screen..": "..program.." --node 1 "..os.getComputerID()
    local function listen()
        local last=os.clock()
        local pulse=os.startTimer(2)
        local panel,filter,connected
        local wait={screen=screen,state="LINKING",reason="Connecting...  Q: exit",help=help}
        -- A local, read-only playlist remains usable while the receiver is
        -- starting. Never start playback or forward a queued click on reconnect.
        local function advance(...)
            if not panel then return end
            local kind=(...)
            if filter and filter~=kind and kind~="terminate" then return end
            local ok,f=coroutine.resume(panel,...)
            if not ok then error(f,0) end
            filter=f
            return coroutine.status(panel)=="dead"
        end
        local function preview()
            wait.state="LINKING"
            wait.reason="Connecting...  Q: exit"
            panel=coroutine.create(function() runMenu(nil,nil,nil,wait) end)
            filter=nil
            advance()
        end
        local function attempt()
            send("open")
            if not id then rednet.send(screen,{scan=sid},link) end
        end
        if not id then preview() else print(help) end
        attempt()
        while true do
            local ev=table.pack(os.pullEvent())
            local e,a,b,p=table.unpack(ev,1,ev.n)
            if quit(e,a) then break end
            if e=="timer" and a==pulse then
                if connected and os.clock()-last>10 then
                    if id then error("Lost SCREEN. "..help,0) end
                    send("close")
                    sid=math.max(sid+1,os.epoch("utc"))
                    connected=false
                    if not panel then preview() end
                end
                if connected then
                    send("ping")
                elseif id then
                    if os.clock()-last>10 then error("No reply. "..help,0) end
                else
                    if wait.state=="LINKING" then
                        wait.state="OFFLINE"
                        wait.reason="No reply. Check modem / ID. Retrying..."
                    end
                    advance("ceciplayer_link")
                    attempt()
                end
                pulse=os.startTimer(2)
            elseif e=="rednet_message" and a==screen and p==link and type(b)=="table"
                and b.scanId==sid and b.slot==1 and not connected and panel then
                if wait.state~="WRONG ID" then
                    wait.state=b.ok and "LINK ONLY" or "NO MONITOR"
                    wait.reason=b.ok and "Link found. Check receiver version / owner ID." or "Check Advanced Monitor on SCREEN."
                    advance("ceciplayer_link")
                end
            elseif e=="rednet_message" and a==screen and p==remote and type(b)=="table"
                 and b.session==sid then
                last=os.clock()
                if b.op=="done" then break
                elseif b.op=="denied" then
                    if id then error("Wrong projector ID. "..help,0) end
                    wait.state="WRONG ID"
                    wait.reason="Receiver expects a different PROJECTOR ID."
                    advance("ceciplayer_link")
                elseif b.op=="ready" then
                    connected=true
                    wait.state="READY"
                    wait.reason="Waiting for screen menu..."
                    advance("ceciplayer_link")
                elseif b.op=="error" then error(tostring(b.value),0)
                elseif b.op=="frame" and type(b.value)=="table" then
                    if panel then
                        pcall(advance,"terminate")
                        panel=nil
                    end
                    connected=true
                    local w,h=term.getSize()
                    for y=1,math.min(h,19) do
                        local row=b.value[y]
                        if type(row)=="table" and type(row[1])=="string" and type(row[2])=="string"
                           and type(row[3])=="string" then
                            term.setCursorPos(1,y)
                            pcall(term.blit,row[1]:sub(1,w),row[2]:sub(1,w),row[3]:sub(1,w))
                        end
                    end
                end
            elseif panel and not connected then
                if e=="key" and a==keys.q then break end
                if advance(table.unpack(ev,1,ev.n)) then break end
                if wait.retry then wait.retry=false attempt() end
            elseif connected and (not panel or (e=="key" and a==keys.q)) then
                if e=="key" and not b and validKey(a) then send("key",a)
                elseif e=="mouse_click" then send("click",nil,b,p)
                elseif e=="mouse_scroll" then send("key",b>0 and keys.down or keys.up) end
            end
        end
        if panel then pcall(advance,"terminate") end
        os.cancelTimer(pulse)
    end
    local ok,why=pcall(listen)
    pcall(send,"close")
    if id~="--size" then term.clear() end
    term.setCursorPos(1,id=="--size" and 4 or 1)
    if not ok then error(why,0) end
end
local function install(slot,peer)
    local path="/startup/cinema.lua"
    local old=readFile(path)
    local marker="-- Ceciplayer Cinema 1"
    if old then
        local first=old:match("^[^\r\n]+")
        assert(first=="-- Cinema Link 1" or first=="-- Cinema Sound 3" or first==marker,
            "Unknown startup file. Use --node instead.")
    end
    local app=shell.getRunningProgram()
    if app:sub(1,1)~="/" then app="/"..app end
    assert(fs.exists(app),"Save Ceciplayer to disk before installing")
    assert(not fs.exists("/startup") or fs.isDir("/startup"),"Existing /startup file")
    fs.makeDir("/startup")
    local tmp="/ceciplayer-boot.tmp"
    assert(not fs.exists(tmp),"Check "..tmp)
    local body=marker.."\nlocal role="..slot.."\n"..("shell.run(%q,'--node','%d','%d')"):format(app,slot,peer)
    local f=assert(fs.open(tmp,"w"))
    f.write(body)
    f.close()
    assert(readFile(tmp)==body,"Startup write failed")
    local backup="/cinema-backup-"..os.epoch("utc")..".lua"
    if old then fs.move(path,backup) print("Backup "..backup) end
    local ok,why=pcall(fs.move,tmp,path)
    if not ok then
        if old and not fs.exists(path) then fs.move(backup,path) end
        error(why,0)
    end
end
local function cinema(runMenu,cmd,a,b)
    if cmd=="--id" then print("ID #"..os.getComputerID()) return end
    if cmd=="--scan" then scan() return end
    if cmd=="--node" or cmd=="--install" then
        local slot=tonumber(a)
        if a=="auto" then
            slot=tonumber((readFile("/startup/cinema.lua") or ""):match("local role=(%d+)"))
        end
        local peer=tonumber(b)
        assert(names[slot] and number(peer) and peer~=os.getComputerID(),
            "Use --node <1-5 or auto> <peer ID>")
        modem()
        if cmd=="--install" then install(slot,peer) end
        if slot==1 then screenNode(peer,runMenu) else speakerNode(slot,peer) end
        return
    end
    if cmd=="--local" then
        return runMenu(a,assert(monitorHere(),"No local Advanced Monitor"))
    end
    if cmd=="--projector" then cmd=a
    else
        local m=monitorHere()
        if m then return runMenu(cmd,m) end
    end
    if not peripheral.find("modem",function(_,m)return m.isWireless() end) then
        print("No local display or wireless modem.")
        print("SCREEN: attach a color monitor.")
        print("PROJECTOR: attach a wireless modem.")
        return
    end
    modem()
    local ids=readIDs() or scan()
    if not ids.SCREEN then
        print("On SCREEN run: ceciplayer --node 1 "..os.getComputerID())
        return
    end
    if cmd and cmd~="--size" and not validMovie(cmd) then error("Invalid video ID",0) end
    projector(ids.SCREEN,cmd,runMenu)
end

-- Appended to the bundled player by catalog.py.
local direct = ...
if direct == "--request" then
    local repo = base:match("githubusercontent%.com/([^/]+/[^/]+)/")
    if repo:lower()=="surfinactant/ceciplayer" then
        print("https://surfinactant.github.io/ceciplayer/")
        return
    end
    print("Request a video on GitHub:")
    print("https://github.com/" .. repo .. "/issues/new")
    print("Include the title and YouTube link.")
    return
end
local function runMenu(direct,monitor,audio,waiting)
if direct == "--size" then measure(monitor) return end
local monitorName = monitor and peripheral.getName(monitor)
local terminal = term.current()
local screens = {terminal, monitor}
local saved = {}
for i, s in ipairs(screens) do
    saved[i] = {s.getTextColor(), s.getBackgroundColor(), s.getCursorPos()}
end
local scale = monitor and monitor.getTextScale()
local library, selection, mode = {}, 1, 1
local modes = {"Single", "All", "Shuffle"}
local status = ""
local function valid(id)
    return type(id) == "string" and #id <= 64 and id:match("^[a-z0-9][a-z0-9_-]*$")
end
local function refresh()
    local response, why, failed = http.get(base .. "index.json?t=" .. os.epoch("utc"))
    if not response then
        if failed then failed.close() end
        error(tostring(why), 0)
    end
    local ok, content = pcall(response.readAll)
    response.close()
    if not ok then error(content, 0) end
    local doc = textutils.unserialiseJSON(content)
    if type(doc) ~= "table" or doc.format ~= "ccvideo-1" or type(doc.videos) ~= "table" then
        error("Bad index.json", 0)
    end
    local old = library[selection]
    local chosen = 1
    for i, row in ipairs(doc.videos) do
        if type(row) ~= "table" or not valid(row.id) or type(row.seconds) ~= "number" then
            error("Bad entry in index.json", 0)
        end
        if old and row.id == old.id then chosen = i end
    end
    library, selection = doc.videos, chosen
    status = #library == 0 and "Library empty. Upload then press R." or ""
end

local function reload()
    local ok, why = pcall(refresh)
    if not ok then
        if why == "Terminated" then error(why, 0) end
        status = "Refresh failed: " .. tostring(why)
    end
end

local function layout(s)
    local w,h = s.getSize()
    local size = math.max(1, h - 5)
    return w,h,size,math.floor((selection-1)/size)*size
end
local function draw(s)
    local w,h,size,offset = layout(s)
    local function line(y, str, fg, bg)
        s.setCursorPos(1,y)
        s.setBackgroundColor(bg or colors.black)
        s.setTextColor(fg or colors.white)
        s.write((str .. (" "):rep(w)):sub(1,w))
    end
    s.setBackgroundColor(colors.black)
    s.clear()
    line(1, " CECIPLAYER   /   " .. #library .. " tracks", colors.black, colors.lime)
    line(2, (" %s    %d/%d"):format(modes[mode],math.min(selection,#library),#library),colors.yellow)
    if waiting then
        local info = "SCREEN #"..waiting.screen.." "..waiting.state
        s.setCursorPos(math.max(1,w-#info+1),2)
        s.write(info)
    end
    for j = 1, size do
        local i = offset + j
        local row = library[i]
        if not row then break end
        local duration = ("%d:%02d"):format(math.floor(row.seconds/60),row.seconds%60)
        local prefix = (i == selection and "> " or "  ") .. i .. ". "
        local label = (prefix .. (row.title or row.id)):sub(1,math.max(1,w-#duration-1))
        line(j+2,label .. (" "):rep(math.max(1,w-#duration-#label)) .. duration,
             colors.white,i == selection and colors.blue or colors.black)
    end
    local selected = library[selection]
    line(h-2,status ~= "" and status or (selected and selected.id or ""),colors.yellow)
    line(h-1," Up/Down  Enter:Play  M:Mode  R:Refresh  Q:Exit", colors.lightGray)
    if waiting then
        line(h-2,status ~= "" and status or waiting.reason,colors.yellow)
        line(h-1,waiting.help,colors.lightGray)
    end
    for i, label in ipairs({"< Prev","Next >","Mode","Refresh","Exit"}) do
        local x = math.floor((i-1)*w/5)+1
        local n = math.floor(i*w/5)-x+1
        s.setCursorPos(x,h)
        s.setBackgroundColor(i%2==0 and colors.gray or colors.cyan)
        s.setTextColor(colors.white)
        s.write((label .. (" "):rep(n)):sub(1,n))
    end
end

local function play(id)
    terminal.setBackgroundColor(colors.black)
    terminal.setTextColor(colors.white)
    terminal.clear()
    terminal.setCursorPos(1,1)
    print("Playing " .. id)
    print("Space/touch: pause   N: next   Q: stop")
    return playMovie(base .. "video/" .. id .. "/manifest.json", {cinema=audio})
end
local function queue()
    local order = {}
    if mode == 3 then
        for i=1,#library do if i ~= selection then order[#order+1]=i end end
        for i=#order,2,-1 do
            local j = math.random(i)
            order[i],order[j] = order[j],order[i]
        end
    end
    while library[selection] do
        local ok, result = pcall(play, library[selection].id)
        if not ok then
            if result == "Terminated" then error(result,0) end
            status = "Playback failed: " .. tostring(result)
            break
        end
        if result == "stop" or (mode == 1 and result ~= "next") then break end
        local following
        if mode == 3 then following = table.remove(order)
        else following = selection + 1 end
        if not following or not library[following] then break end
        selection = following
    end
end
local function main()
    if not http or not http.get then error("HTTP is disabled.",0) end
    if direct then
        if not valid(direct) then error("Usage: ceciplayer [video_id]",0) end
        play(direct)
        return
    end
    if waiting or audio then
        status = "Loading playlist..."
        draw(terminal)
    end
    if monitor then
        monitor.setTextScale(1)
        local w,h = monitor.getSize()
        if w < 40 or h < 10 then monitor.setTextScale(0.5) end
    end
    reload()
    local timer = os.startTimer(60)
    local dirty = true
    while true do
        if dirty then
            for _, s in ipairs(screens) do draw(s) end
            dirty = false
        end
        local event,k,x,y = os.pullEvent()
        local cmd
        local page = select(3,layout(terminal))
        if event == "key" then cmd = k
        elseif (event=="monitor_touch" and k==monitorName) or event=="mouse_click" then
            local w,h,n,offset = layout(event=="monitor_touch" and monitor or terminal)
            page = n
            if y==h then
                cmd = ({keys.pageUp,keys.pageDown,keys.m,keys.r,keys.q})[math.ceil(x*5/w)]
            elseif y>=3 and y<=h-3 and library[offset+y-2] then
                selection, cmd = offset+y-2, keys.enter
            end
        elseif event=="mouse_scroll" then cmd = k>0 and keys.down or keys.up end
        if event=="ceciplayer_link" then dirty=true end
        if waiting and cmd==keys.x then cmd=keys.q end
        if event == "term_resize" or event == "monitor_resize" then dirty = true end
        if cmd then status, dirty = "", true end
        if event == "timer" and k == timer then
            reload()
            dirty = true
            timer = os.startTimer(60)
        end
        if cmd == keys.q then os.cancelTimer(timer) return
        elseif cmd == keys.up then selection = selection-1
        elseif cmd == keys.down then selection = selection+1
        elseif cmd == keys.pageUp then selection = selection-page
        elseif cmd == keys.pageDown then selection = selection+page
        elseif cmd == keys.m then mode = mode % 3 + 1
        elseif cmd == keys.r then
            if waiting then waiting.retry=true end
            if audio then audio.test() end
            reload()
        elseif cmd == keys.enter then
            os.cancelTimer(timer)
            if waiting then waiting.retry=true
            else queue() end
            timer = os.startTimer(60)
        end
        selection = math.max(1,math.min(selection,#library))
    end
end
local ok, why = pcall(main)
if monitor then pcall(monitor.setTextScale,scale) end
for i,s in ipairs(screens) do
    pcall(function()
        local old = saved[i]
        s.setTextColor(old[1])
        s.setBackgroundColor(old[2])
        s.clear()
        s.setCursorPos(old[3],old[4])
    end)
end
if not ok then error(why,0) end

end
cinema(runMenu, ...)
