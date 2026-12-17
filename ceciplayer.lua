-- Ceciplayer generated v1 f51f784249b7216c20c49a27201d4c3c1f2f5cb404037f9d1ad6bb4de5114263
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
    local speaker = peripheral.find("speaker", function(_, device)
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
-- Appended to the bundled player by catalog.py.
local direct = ...
if direct == "--request" then
    local repo = base:match("githubusercontent%.com/([^/]+/[^/]+)/")
    print("Request a video on GitHub:")
    print("https://github.com/" .. repo .. "/issues/new")
    print("Include the title and YouTube link.")
    return
end
local monitor = peripheral.find("monitor", function(_, m) return m.isColor() end)
if not monitor then error("Connect an Advanced Monitor.", 0) end
if direct == "--size" then
    local old = monitor.getTextScale()
    local ok, w, h = pcall(function()
        monitor.setTextScale(0.5)
        return monitor.getSize()
    end)
    monitor.setTextScale(old)
    if not ok then error(w, 0) end
    print(("Scale 0.5: %dx%d cells"):format(w,h))
    print(("Video: %dx%d"):format(2*w,3*h))
    return
end
local monitorName = peripheral.getName(monitor)
local terminal = term.current()
local screens = {terminal, monitor}
local saved = {}
for i, s in ipairs(screens) do
    saved[i] = {s.getTextColor(), s.getBackgroundColor(), s.getCursorPos()}
end
local scale = monitor.getTextScale()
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
    return playMovie(base .. "video/" .. id .. "/manifest.json", {})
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
    monitor.setTextScale(1)
    local w,h = monitor.getSize()
    if w < 40 or h < 10 then monitor.setTextScale(0.5) end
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
        elseif cmd == keys.r then reload()
        elseif cmd == keys.enter then
            os.cancelTimer(timer)
            queue()
            timer = os.startTimer(60)
        end
        selection = math.max(1,math.min(selection,#library))
    end
end
local ok, why = pcall(main)
pcall(monitor.setTextScale,scale)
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
